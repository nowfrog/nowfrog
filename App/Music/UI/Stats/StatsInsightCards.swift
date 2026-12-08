import NowfrogCore
import SwiftUI

// Second-part cards of Stats (SF `ui/stats/InsightCards.tsx`): Discovery, Your artists (labels), Most skipped.

/// Integer percent; a small but non-zero share stays 1 %, not 0 %.
private func statsPercent(_ share: Double) -> Int {
    share > 0 ? max(1, Int(jsRound(share * 100))) : 0
}

/// Discovery (mockup Stats.dc.html): how many new artists in the period, their share of the counted minutes and their
/// circles in a horizontal list (an artist with id opens its page). Without new artists a kind sentence (in the first
/// two weeks of history it says Discovery starts later). Not on All Time: the caller does not mount it.
struct StatsDiscoverySection: View {
    let discovery: StatsDiscoveryCard
    let ui: MusicUI

    /// New artists in the strip (the big number counts them all) and their photo side.
    static let shown = 20
    static let art: CGFloat = 56

    var body: some View {
        StatsGlassCard(title: SFText.t("stats.discovery.title")) {
            if discovery.count == 0 {
                Text(SFText.t(discovery.warmup ? "stats.discovery.warmup" : "stats.discovery.none"))
                    .font(.sf(15))
                    .foregroundStyle(StatsColors.secondary)
                    .padding(.vertical, 8)
            } else {
                summary
                strip
            }
        }
    }

    private var summary: some View {
        let count = discovery.count
        let pct = statsPercent(discovery.share)
        return VStack(alignment: .leading, spacing: 0) {
            AnimatedNumber(value: Double(count))
                .font(.sf(34, weight: .heavy))
                .tracking(-1)
                .foregroundStyle(StatsColors.text)
            Text(SFText.t("stats.discovery.count", ["count": .number(Double(count))]))
                .font(.sf(15, weight: .semibold))
                .foregroundStyle(StatsColors.soft)
            Text(SFText.t("stats.discovery.share", ["pct": .number(Double(pct))]))
                .font(.sf(13))
                .lineSpacing(2)
                .foregroundStyle(StatsColors.soft)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SFText.t("stats.discovery.a11y", ["count": .number(Double(count)), "pct": .number(Double(pct))]))
    }

    /// The list scrolls to the card's edges.
    private var strip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(Array(discovery.artists.prefix(Self.shown)), id: \.key) { a in
                    StatsNewArtist(artist: a, ui: ui)
                }
            }
            .padding(.horizontal, StatsLayout.cardPaddingH)
        }
        .padding(.horizontal, -StatsLayout.cardPaddingH)
        .padding(.top, 4)
    }
}

/// Circle and name of a new artist; without id it is not tappable.
private struct StatsNewArtist: View {
    let artist: RankedArtist
    let ui: MusicUI

    private var face: some View {
        VStack(spacing: 6) {
            StatsArtistAvatar(name: artist.name, artworkUrl: artist.artworkUrl, size: StatsDiscoverySection.art)
            Text(artist.name)
                .font(.sf(12, weight: .semibold))
                .foregroundStyle(StatsColors.text)
                .lineLimit(1)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
        .frame(width: StatsDiscoverySection.art + 8)
    }

    var body: some View {
        if let id = artist.artistId {
            Button {
                ui.open(.artist(id: id, seed: ArtistSummary(id: id, name: artist.name, artworkUrl: artist.artworkUrl)))
            } label: { face }
                .buttonStyle(PressOpacityStyle(pressed: 0.6))
                .accessibilityLabel(artist.name)
        } else {
            face
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(artist.name)
        }
    }
}

/// Look of each label: symbol, colour (the rings' colours) and name.
private enum StatsLabelLook {
    case newFlame, oldLove, inLoop

    var symbol: String {
        switch self {
        case .newFlame: "flame.fill"
        case .oldLove: "heart.fill"
        case .inLoop: "repeat"
        }
    }

    var color: Color {
        switch self {
        case .newFlame: Color(hex: 0xFF4D5E)
        case .oldLove: Color(hex: 0x7B2FF7)
        case .inLoop: Color(hex: 0x38E1C6)
        }
    }

    var name: String {
        switch self {
        case .newFlame: SFText.t("stats.label.newFlame")
        case .oldLove: SFText.t("stats.label.oldLove")
        case .inLoop: SFText.t("stats.label.inLoop")
        }
    }
}

/// Your artists: «New flame», «Old love» and «In loop» (Insights.artistLabels). An artist with id opens its page; a
/// track in loop plays. Without labels the caller does not mount it.
struct StatsLabelsCard: View {
    let labels: [ArtistLabel]
    let ui: MusicUI

    var body: some View {
        StatsGlassCard(title: SFText.t("stats.labels.title")) {
            VStack(spacing: 0) {
                ForEach(Array(labels.enumerated()), id: \.offset) { _, label in
                    row(label)
                }
            }
            .padding(.horizontal, -StatsLayout.cardPaddingH)
        }
    }

    @ViewBuilder private func row(_ label: ArtistLabel) -> some View {
        switch label {
        case .inLoop(let track, let plays):
            let detail = SFText.t("stats.label.inLoop.detail", ["count": .number(Double(plays)),
                                                                "days": .number(Double(Insights.loopWindowDays))])
            StatsLabelRow(look: .inLoop, name: track.title, detail: detail) {
                ui.playAll([track], context: StatsPlayContext.make("labels"))
            }
        case .oldLove(let artist, let gapDays):
            let detail = SFText.t("stats.label.oldLove.detail", ["count": .number(Double(gapDays))])
            StatsLabelRow(look: .oldLove, name: artist.name, detail: detail, action: openAction(artist.artistId, artist.name))
        case .newFlame(let artist):
            let detail = SFText.t("stats.label.newFlame.detail", ["top": .number(Double(Insights.newFlameTop))])
            StatsLabelRow(look: .newFlame, name: artist.name, detail: detail,
                          action: openAction(artist.artistId, artist.name, artworkUrl: artist.artworkUrl))
        }
    }

    private func openAction(_ id: String?, _ name: String, artworkUrl: String? = nil) -> (() -> Void)? {
        guard let id else { return nil }
        let ui = ui
        return { ui.open(.artist(id: id, seed: ArtistSummary(id: id, name: name, artworkUrl: artworkUrl))) }
    }
}

private struct StatsLabelRow: View {
    let look: StatsLabelLook
    let name: String
    let detail: String
    /// Without: the row is not tappable (artist without id).
    let action: (() -> Void)?

    init(look: StatsLabelLook, name: String, detail: String, action: (() -> Void)?) {
        self.look = look
        self.name = name
        self.detail = detail
        self.action = action
    }

    private var a11y: String {
        SFText.t("stats.label.a11y", ["label": .string(look.name), "name": .string(name), "detail": .string(detail)])
    }

    private var content: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(look.color.opacity(0.2))
                .frame(width: StatsLayout.rankArt, height: StatsLayout.rankArt)
                .overlay {
                    Image(systemName: look.symbol).font(.system(size: 18, weight: .semibold)).foregroundStyle(look.color)
                }
            VStack(alignment: .leading, spacing: 1) {
                Text(look.name).font(.sf(12, weight: .bold)).foregroundStyle(look.color).lineLimit(1)
                Text(name).font(.sf(15, weight: .semibold)).foregroundStyle(StatsColors.text).lineLimit(1)
                Text(detail).font(.sf(13)).foregroundStyle(StatsColors.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    var body: some View {
        if let action {
            Button(action: action) { content }
                .buttonStyle(StatsRowStyle(verticalPadding: 8, minHeight: 0))
                .accessibilityLabel(a11y)
        } else {
            content
                .modifier(StatsStaticRow(verticalPadding: 8, minHeight: 0))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(a11y)
        }
    }
}

/// Most skipped tracks of the period (up to 5), with how many times. Without tracks the caller does not mount it.
struct StatsSkippedCard: View {
    let skipped: [SkippedTrack]

    var body: some View {
        StatsGlassCard(title: SFText.t("stats.skipped.title")) {
            VStack(spacing: 0) {
                ForEach(skipped, id: \.track.id) { item in
                    StatsSkippedRow(item: item)
                }
            }
            .padding(.horizontal, -StatsLayout.cardPaddingH)
        }
    }
}

private struct StatsSkippedRow: View {
    let item: SkippedTrack

    var body: some View {
        let track = item.track
        let artists = track.artists.joined(separator: ", ")
        let value = SFText.t("stats.skips", ["count": .number(Double(item.skips))])
        HStack(spacing: 12) {
            SFArtwork(url: track.artworkUrl, size: StatsLayout.rankArt, radius: 6)
            VStack(alignment: .leading, spacing: 1) {
                Text(track.title).font(.sf(15, weight: .semibold)).foregroundStyle(StatsColors.text).lineLimit(1)
                if !artists.isEmpty {
                    Text(artists).font(.sf(13)).foregroundStyle(StatsColors.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(value).font(.sf(13, weight: .semibold)).monospacedDigit().foregroundStyle(StatsColors.secondary)
        }
        .modifier(StatsStaticRow())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(artists.isEmpty ? "\(track.title), \(value)" : "\(track.title), \(artists), \(value)")
    }
}

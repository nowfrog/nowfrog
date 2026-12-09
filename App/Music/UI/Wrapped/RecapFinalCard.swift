import NowfrogCore
import SwiftUI

/// The session's «Top <year>» playlist: to create, being created, created (Library id).
enum RecapPlaylist: Equatable {
    case idle, busy, done(Int64)
}

/// Final card: summary (minutes, personality, first 5 artists and first 5 tracks with plays) and the buttons «Create
/// Top <year> Playlist» (then «Open Playlist») and «Share».
struct RecapFinalCard: View {
    let data: WrappedData
    let playlist: RecapPlaylist
    let onPlaylist: () -> Void
    let onShare: () -> Void

    private var year: String { RecapText.year(data.year) }

    var body: some View {
        VStack(spacing: 10) {
            header
                .allowsHitTesting(false)
            RecapFinalSummary(data: data)
                .recapPop(200)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
            buttons
                .padding(.bottom, 2)
                .recapRise(1100)
        }
        .padding(.top, 6)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            RecapTitle(text: SFText.t("wrapped.final.title", ["year": .string(year)]))
            if let since = data.since {
                Text(SFText.t("stats.since", ["date": .string(RecapText.dayMonth(since))]))
                    .font(.sf(16, weight: .semibold))
                    .foregroundStyle(RecapStyle.soft)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
                    .recapRise(100)
            }
        }
    }

    private var buttons: some View {
        VStack(spacing: 10) {
            // without tracks there is no playlist to create
            if !data.tracks.isEmpty { playlistButton }
            shareButton
        }
    }

    private var playlistLabel: String {
        if case .done = playlist { return SFText.t("wrapped.final.openPlaylist") }
        return SFText.t("wrapped.final.createPlaylist", ["year": .string(year)])
    }

    private var playlistButton: some View {
        let busy = playlist == .busy
        return Button(action: onPlaylist) {
            ZStack {
                if busy {
                    ProgressView().tint(RecapStyle.mockupBase)
                } else {
                    Text(playlistLabel)
                        .font(.sf(16, weight: .heavy))
                        .foregroundStyle(RecapStyle.mockupBase)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
            }
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background(Color.white, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(PressOpacityStyle())
        .disabled(busy)
        // also while creating (spinner): VoiceOver says which action is running
        .accessibilityLabel(playlistLabel)
    }

    private var shareButton: some View {
        Button(action: onShare) {
            HStack(spacing: 8) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 17, weight: .semibold))
                Text(SFText.t("wrapped.final.share"))
                    .font(.sf(16, weight: .heavy))
            }
            .foregroundStyle(RecapStyle.text)
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .contentShape(Capsule())
        }
        .buttonStyle(PressOpacityStyle())
        .musicGlass(in: Capsule())
    }
}

/// The glass summary of the final card.
private struct RecapFinalSummary: View {
    let data: WrappedData

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                stat(SFText.t("wrapped.final.minutes")) {
                    Text(RecapText.number(Int(jsRound(data.totals.minutes))))
                        .font(.sf(32, weight: .black))
                        .tracking(-1)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                }
                if let band = data.personality {
                    stat(SFText.t("wrapped.final.personality")) {
                        Text(Wrapped.personalityName(band, translator: SFText.translator))
                            .font(.sf(20, weight: .heavy))
                            .tracking(-0.3)
                            .lineLimit(2)
                            .minimumScaleFactor(0.7)
                    }
                }
            }
            HStack(alignment: .top, spacing: 16) {
                if !data.artists.isEmpty { artistList }
                if !data.tracks.isEmpty { trackList }
            }
        }
        .foregroundStyle(RecapStyle.text)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private func stat<V: View>(_ title: String, @ViewBuilder value: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            label(title)
            value()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.sf(12, weight: .bold))
            .tracking(0.6)
            .textCase(.uppercase)
            .foregroundStyle(RecapStyle.soft)
    }

    private func item(_ rank: Int, _ name: String) -> some View {
        Text(SFText.t("wrapped.share.item", ["rank": .string(RecapText.number(rank)), "name": .string(name)]))
            .font(.sf(14, weight: .bold))
            .lineLimit(1)
    }

    private var artistList: some View {
        VStack(alignment: .leading, spacing: 4) {
            label(SFText.t("stats.topArtists"))
            ForEach(Array(data.artists.prefix(5).enumerated()), id: \.offset) { i, a in
                item(i + 1, a.name)
                    .recapRise(500 + Double(i) * 90)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var trackList: some View {
        VStack(alignment: .leading, spacing: 4) {
            label(SFText.t("stats.topTracks"))
            ForEach(Array(data.tracks.prefix(5).enumerated()), id: \.offset) { i, r in
                VStack(alignment: .leading, spacing: 0) {
                    item(i + 1, r.track.title)
                    Text(RecapText.plays(r.plays))
                        .font(.sf(11, weight: .semibold))
                        .foregroundStyle(RecapStyle.soft)
                        .lineLimit(1)
                        .padding(.top, -2)
                }
                .recapRise(600 + Double(i) * 90)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The card of a kind (the intro shows before the data too: the year is already known). Everything but the quiz
/// answers and the final buttons lets touches through to the story's tap layer.
struct RecapStoryCard: View {
    let kind: WrappedCardKind
    let year: Int
    let session: RecapSession
    let window: CGSize

    var body: some View {
        if let data = session.data, kind != .intro {
            card(data)
        } else {
            RecapIntroCard(year: year, since: session.data?.since, window: window)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder private func card(_ data: WrappedData) -> some View {
        switch kind {
        case .quiz:
            RecapQuizCard(data: data, seed: session.seed, answered: session.story.answered) { session.answer() }
        case .final:
            RecapFinalCard(data: data, playlist: session.playlist, onPlaylist: { session.onPlaylist() },
                           onShare: { session.share() })
        default:
            still(data)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder private func still(_ data: WrappedData) -> some View {
        switch kind {
        case .minutes: RecapMinutesCard(data: data, window: window)
        case .artist: RecapArtistCard(data: data, window: window)
        case .topArtists: RecapTopArtistsCard(data: data)
        case .track: RecapTrackCard(data: data, window: window)
        case .topTracks: RecapTopTracksCard(data: data)
        case .when: RecapWhenCard(data: data, window: window)
        case .mood: RecapMoodCard(data: data)
        case .discovered: RecapDiscoveredCard(data: data)
        case .skipped: RecapSkippedCard(data: data, window: window)
        case .topDay: RecapTopDayCard(data: data)
        case .intro, .quiz, .final: RecapIntroCard(year: year, since: data.since, window: window)
        }
    }
}

import NowfrogCore
import SwiftUI

// MARK: - discovered artists

/// Discovered artists: the number counting, then the best find with a spinning sparkle and its track.
struct RecapDiscoveredCard: View {
    let data: WrappedData
    @Environment(\.musicTransitions) private var transitions

    var body: some View {
        let discovered = data.discovered
        RecapCard(title: SFText.t("wrapped.discovered.title")) {
            AnimatedNumber(value: Double(discovered.count), alignment: .center)
                .font(.sf(104, weight: .black))
                .tracking(-3)
                .foregroundStyle(RecapStyle.text)
            RecapFont.unit(SFText.t("stats.discovery.count", ["count": .number(Double(discovered.count))]))
                .recapRise(500)
            if let top = discovered.top {
                RecapAvatar(name: top.name, url: top.artworkUrl, size: 112)
                    .overlay(alignment: .topTrailing) { sparkle.offset(x: 10, y: -10) }
                    .padding(.top, 18)
                    .recapPop(1000)
            }
        } footer: {
            if let top = discovered.top {
                RecapFont.strong(SFText.t("wrapped.discovered.top", ["name": .string(top.name)]))
                    .recapRise(1400)
                if let track = discovered.topTrack {
                    RecapFont.small(RecapText.trackWithPlays(track))
                        .recapRise(1600)
                }
            }
        }
    }

    private var sparkle: some View {
        let fade = transitions == .fade
        return RecapLoop(paused: fade) { t in
            Image(systemName: "sparkles")
                .font(.system(size: 30))
                .foregroundStyle(Color(hex: 0xFFE58A))
                .rotationEffect(.degrees(fade ? 0 : RecapAnim.spin(t, period: 6)))
        }
        .accessibilityHidden(true)
    }
}

// MARK: - most skipped

/// The most skipped track, self-mocking: the cover wobbles as if saying «no, come on»; still with fade.
struct RecapSkippedCard: View {
    let data: WrappedData
    let window: CGSize
    @Environment(\.musicTransitions) private var transitions

    var body: some View {
        if let skipped = data.skipped {
            let size = min(210, (window.width * 0.5).rounded())
            RecapCard(title: SFText.t("wrapped.skipped.title")) {
                cover(skipped, size: size)
            } footer: {
                footer(skipped)
            }
        }
    }

    private func cover(_ skipped: SkippedTrack, size: CGFloat) -> some View {
        let fade = transitions == .fade
        return RecapLoop(paused: fade) { t in
            SFArtwork(url: skipped.track.artworkUrl, size: size, radius: 16)
                .rotationEffect(.degrees(fade ? 0 : Self.wobble(t)))
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.5), radius: 28, x: 0, y: 22)
        .overlay(alignment: .bottomTrailing) {
            Image(systemName: "forward.fill")
                .font(.system(size: 22))
                .foregroundStyle(RecapStyle.text)
                .frame(width: 48, height: 48)
                .background(RecapStyle.accent, in: Circle())
                .offset(x: 14, y: 14)
                .recapPop(900)
        }
        .recapPop(200)
    }

    /// After 700 ms: −9°, 9°, −6°, 4°, 0° then a 1.5 s rest, repeated.
    private static func wobble(_ t: Double) -> Double {
        guard t > 0.7 else { return 0 }
        let frames: [(value: Double, duration: Double)] = [(-9, 0.13), (9, 0.24), (-6, 0.2), (4, 0.17), (0, 0.14), (0, 1.501)]
        let local = (t - 0.7).truncatingRemainder(dividingBy: 2.381)
        return RecapAnim.steps(local, from: 0, frames)
    }

    @ViewBuilder private func footer(_ skipped: SkippedTrack) -> some View {
        RecapFont.hero(skipped.track.title, small: true)
            .recapRise(600)
        if !skipped.track.artists.isEmpty {
            RecapFont.detail(RecapText.artists(skipped.track), lines: 1)
                .recapRise(700)
        }
        RecapChip(text: chipText(skipped))
            .recapRise(900)
        RecapFont.small(SFText.t("wrapped.skipped.joke"), lines: nil)
            .recapRise(1500)
    }

    private func chipText(_ skipped: SkippedTrack) -> String {
        let count = SFText.t("wrapped.skipped.count", ["count": .number(Double(skipped.skips))])
        guard let plays = data.tracks.first(where: { $0.track.id == skipped.track.id })?.plays else { return count }
        return RecapText.pair(count, RecapText.plays(plays))
    }
}

// MARK: - top day

/// The day with the most minutes: a calendar sheet dropping into place, then the day's number popping in.
struct RecapTopDayCard: View {
    let data: WrappedData

    var body: some View {
        if let day = data.topDay {
            RecapCard(title: SFText.t("wrapped.topDay.title")) {
                calendar(day.date)
                    .recapAppear(150, RecapMotionStyle(gain: 2, turnFrom: -16, offsetFrom: CGSize(width: 0, height: -140)))
            } footer: {
                footer(day)
            }
        }
    }

    private func calendar(_ date: Date) -> some View {
        let dayNumber = Calendar.current.component(.day, from: date)
        return VStack(spacing: 0) {
            Text(SFText.formats.month(date, withYear: false))
                .font(.sf(18, weight: .heavy))
                .tracking(1)
                .textCase(.uppercase)
                .foregroundStyle(RecapStyle.text)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .padding(12)
                .frame(maxWidth: .infinity)
                .background(RecapStyle.accent)
            VStack(spacing: 0) {
                Text(RecapText.number(dayNumber))
                    .font(.system(size: 92, weight: .black))
                    .tracking(-3)
                    .foregroundStyle(RecapStyle.mockupBase)
                    .recapPop(750)
                Text(SFText.formats.weekday(date))
                    .font(.sf(16, weight: .bold))
                    .foregroundStyle(Color(hex: 0x55505E))
                    .lineLimit(1)
                    .padding(.top, -6)
                    .recapRise(950)
            }
            .padding(.top, 4)
            .padding(.bottom, 16)
            .padding(.horizontal, 12)
        }
        .frame(width: 190)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SFText.formats.longDate(date))
    }

    @ViewBuilder private func footer(_ day: WrappedTopDay) -> some View {
        RecapFont.strong(SFText.t("wrapped.topDay.minutes", ["count": .number(jsRound(day.minutes))]))
            .recapRise(1200)
        if let track = day.track {
            let title = SFText.t("wrapped.topDay.track", ["track": .string(track.track.title)])
            let plays = SFText.t("wrapped.topDay.plays", ["count": .number(Double(track.plays))])
            RecapFont.small(RecapText.pair(title, plays))
                .recapRise(1400)
        }
    }
}

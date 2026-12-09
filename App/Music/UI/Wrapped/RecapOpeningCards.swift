import NowfrogCore
import SwiftUI

// MARK: - intro

/// A note floating up in the intro (fixed positions: x as a fraction of the width).
private struct RecapNoteSpec: Sendable {
    let x: Double
    let size: CGFloat
    let delay: Double
    let duration: Double
    let symbol: String
}

private let recapNotes: [RecapNoteSpec] = [
    RecapNoteSpec(x: 0.08, size: 26, delay: 0, duration: 6.4, symbol: "music.note"),
    RecapNoteSpec(x: 0.3, size: 18, delay: 1.8, duration: 7.2, symbol: "sparkle"),
    RecapNoteSpec(x: 0.52, size: 30, delay: 0.9, duration: 6.9, symbol: "music.quarternote.3"),
    RecapNoteSpec(x: 0.72, size: 20, delay: 2.6, duration: 6.1, symbol: "music.note"),
    RecapNoteSpec(x: 0.86, size: 24, delay: 0.4, duration: 7.6, symbol: "sparkle"),
]

/// Notes rising and swaying across the intro (full transitions only).
private struct RecapFloatingNotes: View {
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        RecapLoop(paused: false) { t in
            ZStack(alignment: .topLeading) {
                ForEach(recapNotes.indices, id: \.self) { i in
                    note(recapNotes[i], t)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func note(_ spec: RecapNoteSpec, _ t: Double) -> some View {
        // withDelay(withRepeat(0 → 1 linear)): 0 before the delay (invisible), then a sawtooth
        let v = t < spec.delay ? 0 : ((t - spec.delay) / spec.duration).truncatingRemainder(dividingBy: 1)
        let fade = v < 0.15 ? v / 0.15 : (v > 0.8 ? (1 - v) / 0.2 : 1)
        let sway = sin(v * .pi * 4) * 14
        let turn = sin(v * .pi * 2) * 18
        let x = CGFloat(spec.x) * width + CGFloat(sway)
        let y = CGFloat(1 - v) * height
        return Image(systemName: spec.symbol)
            .font(.system(size: spec.size))
            .foregroundStyle(RecapStyle.text)
            .rotationEffect(.degrees(turn))
            .offset(x: x, y: y)
            .opacity(0.55 * max(0, fade))
    }
}

/// Hint at the bottom pulsing slowly (still with fade).
private struct RecapPulsingHint: View {
    let text: String
    @Environment(\.musicTransitions) private var transitions

    var body: some View {
        let fade = transitions == .fade
        RecapLoop(paused: fade) { t in
            Text(text)
                .font(.sf(15, weight: .bold))
                .foregroundStyle(RecapStyle.soft)
                .multilineTextAlignment(.center)
                .opacity(fade ? 0.85 : Self.pulse(t))
        }
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity)
        .recapRise(1200)
    }

    /// 1 → 0.4 → 1, 900 ms each way, repeated.
    private static func pulse(_ t: Double) -> Double {
        let local = t.truncatingRemainder(dividingBy: 1.8)
        return RecapAnim.steps(local, from: 1, [(0.4, 0.9), (1, 0.9)])
    }
}

/// Intro «Your year in music»: the big year popping out with a turn, notes rising, «with your listening since …» once
/// the data arrives (the year is known at once: the card shows before the data).
struct RecapIntroCard: View {
    let year: Int
    let since: Date?
    let window: CGSize
    @Environment(\.musicTransitions) private var transitions

    var body: some View {
        VStack(spacing: 10) {
            VStack(spacing: 12) {
                Text(SFText.t("wrapped.intro.title"))
                    .font(.sf(22, weight: .heavy))
                    .tracking(-0.3)
                    .foregroundStyle(RecapStyle.soft)
                    .multilineTextAlignment(.center)
                    .recapRise(0)
                yearText
                Text(SFText.t("wrapped.intro.subtitle"))
                    .font(.sf(18, weight: .bold))
                    .foregroundStyle(RecapStyle.soft)
                    .multilineTextAlignment(.center)
                    .recapRise(700)
                if let since {
                    RecapChip(text: SFText.t("wrapped.intro.since", ["date": .string(RecapText.dayMonth(since))]))
                        .recapRise(300)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            RecapPulsingHint(text: SFText.t("wrapped.intro.hint"))
        }
        .padding(.top, 6)
        .background {
            if transitions == .full {
                RecapFloatingNotes(width: window.width - RecapStyle.margin * 2, height: window.height * 0.7)
            }
        }
    }

    private var yearText: some View {
        let size = min(132, (window.width * 0.32).rounded())
        return Text(RecapText.year(year))
            .font(.system(size: size, weight: .black))
            .tracking(-4)
            .monospacedDigit()
            .foregroundStyle(RecapStyle.text)
            .lineLimit(1)
            .recapAppear(250, .appear(from: 0.4, turn: -14))
    }
}

// MARK: - minutes

/// Equalizer under the minutes: bars jumping at different paces (still with fade).
private struct RecapEqualizer: View {
    static let bars = 15
    static let height: CGFloat = 46
    @Environment(\.musicTransitions) private var transitions

    var body: some View {
        let fade = transitions == .fade
        RecapLoop(paused: fade) { t in
            HStack(alignment: .bottom, spacing: 5) {
                ForEach(0..<Self.bars, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.white.opacity(0.85))
                        .frame(width: 7, height: Self.height)
                        .scaleEffect(x: 1, y: fade ? Self.rest(i) : Self.level(i, t), anchor: .bottom)
                }
            }
            .frame(height: Self.height)
        }
        .accessibilityHidden(true)
    }

    private static func rest(_ i: Int) -> Double { 0.3 + 0.5 * abs(sin(Double(i) * 1.7)) }

    /// SF EqBar: after i × 40 ms, up to 1 (ease-out quad) then down to its low (ease-in quad), back and forth.
    private static func level(_ i: Int, _ t: Double) -> Double {
        let start = Double(i) * 0.04
        let from = rest(i)
        guard t > start else { return from }
        let up = (260 + Double((i * 97) % 220)) / 1000
        let down = up + 0.08
        let low = 0.15 + Double(i % 3) * 0.1
        let half = up + down
        let local = (t - start).truncatingRemainder(dividingBy: 2 * half)
        let x = local <= half ? local : 2 * half - local
        if x <= up { return from + (1 - from) * RecapAnim.outQuad(x / up) }
        return 1 + (low - 1) * RecapAnim.inQuad((x - up) / down)
    }
}

/// Minutes of the year: the number counts up to the total, with an equalizer and the fun comparison.
struct RecapMinutesCard: View {
    let data: WrappedData
    let window: CGSize

    var body: some View {
        let minutes = Int(jsRound(data.totals.minutes))
        let comparison = Wrapped.minutesComparison(data.totals.minutes, translator: SFText.translator)
        RecapCard(title: SFText.t("wrapped.minutes.title")) {
            AnimatedNumber(value: Double(minutes), alignment: .center)
                .font(.sf(Self.bigNumberSize(minutes, width: window.width, max: 108), weight: .black))
                .tracking(-3)
                .foregroundStyle(RecapStyle.text)
                .recapAppear(150, .appear(from: 0.7))
            RecapFont.unit(SFText.t("wrapped.minutes.unit", ["count": .number(Double(minutes))]))
                .recapRise(700)
            RecapEqualizer()
                .padding(.top, 10)
                .recapRise(400)
        } footer: {
            if let comparison {
                Text(comparison)
                    .font(.sf(16, weight: .bold))
                    .foregroundStyle(RecapStyle.text)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .recapRise(1300)
            }
        }
    }

    /// Width of a big number: digits plus thousands separators, as large as fits (at most `max`).
    static func bigNumberSize(_ n: Int, width: CGFloat, max cap: CGFloat) -> CGFloat {
        let digits = Swift.max(1, Int(log10(Double(Swift.max(1, n))).rounded(.down)) + 1)
        let chars = Double(digits) + (Double(digits - 1) / 3).rounded(.down) * 0.5
        let fit = ((Double(width) - Double(RecapStyle.margin) * 2) / (chars * 0.64)).rounded(.down)
        return Swift.min(cap, CGFloat(fit))
    }
}

// MARK: - artist of the year

/// Artist of the year: a dashed ring spinning (fast at first, like a drum roll), then the photo popping in with a
/// bounce, name and minutes rising, and the artist's most played track.
struct RecapArtistCard: View {
    let data: WrappedData
    let window: CGSize
    @Environment(\.musicTransitions) private var transitions

    var body: some View {
        if let artist = data.artists.first {
            let size = min(220, (window.width * 0.54).rounded())
            RecapCard(title: SFText.t("wrapped.artist.title")) {
                photo(artist, size: size)
            } footer: {
                footer(artist)
            }
        }
    }

    private func photo(_ artist: WrappedArtist, size: CGFloat) -> some View {
        RecapAvatar(name: artist.name, url: artist.artist.artworkUrl, size: size)
            .padding(6)
            .background(Color.white.opacity(0.15), in: Circle())
            .shadow(color: .black.opacity(0.5), radius: 30, x: 0, y: 24)
            .recapAppear(900, .appear(from: 0.3, turn: 25))
            .background { ring(size + 60) }
    }

    private func ring(_ ring: CGFloat) -> some View {
        let fade = transitions == .fade
        return RecapLoop(paused: fade) { t in
            Circle()
                .strokeBorder(Color.white.opacity(0.4), style: StrokeStyle(lineWidth: 2, dash: [6, 6]))
                .rotationEffect(.degrees(fade ? 0 : RecapAnim.spin(t, period: 18, spinUp: 1.4)))
        }
        .frame(width: ring, height: ring)
        .recapRise(100)
    }

    @ViewBuilder private func footer(_ artist: WrappedArtist) -> some View {
        RecapFont.hero(artist.name)
            .recapRise(1500)
        let pct = max(1, Int(jsRound(artist.share * 100)))
        let minutes = RecapText.minutes(Int(jsRound(artist.minutes)))
        RecapFont.detail(SFText.t("wrapped.artist.detail", ["minutes": .string(minutes), "pct": .number(Double(pct))]))
            .recapRise(1700)
        if let top = artist.topTrack {
            RecapFont.small(SFText.t("wrapped.artist.track", ["track": .string(RecapText.trackWithPlays(top))]))
                .recapRise(1900)
        }
    }
}

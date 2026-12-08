import NowfrogCore
import SwiftUI

// MARK: - song of the year

/// A vinyl record: dark disc, two grooves, the accent label with the spindle hole.
private struct RecapVinyl: View {
    let diameter: CGFloat

    var body: some View {
        let groove = Color.white.opacity(0.09)
        ZStack {
            Circle().fill(Color(hex: 0x111114))
            Circle().stroke(groove, lineWidth: 1).frame(width: diameter * 0.8, height: diameter * 0.8)
            Circle().stroke(groove, lineWidth: 1).frame(width: diameter * 0.62, height: diameter * 0.62)
            Circle().fill(RecapStyle.accent).frame(width: diameter * 0.34, height: diameter * 0.34)
            Circle().fill(Color(hex: 0x111114)).frame(width: 8, height: 8)
        }
        .frame(width: diameter, height: diameter)
    }
}

/// Song of the year: the cover drops into place and a vinyl slides out from behind it, spinning.
struct RecapTrackCard: View {
    let data: WrappedData
    let window: CGSize
    @Environment(\.musicTransitions) private var transitions

    var body: some View {
        if let top = data.tracks.first {
            let size = min(240, (window.width * 0.56).rounded())
            RecapCard(title: SFText.t("wrapped.track.title")) {
                stage(top, size: size)
            } footer: {
                footer(top)
            }
        }
    }

    private func stage(_ top: RankedTrack, size: CGFloat) -> some View {
        ZStack {
            vinyl(size: size)
            SFArtwork(url: top.track.artworkUrl, size: size, radius: 16)
                .shadow(color: .black.opacity(0.5), radius: 28, x: 0, y: 22)
                .recapAppear(200, RecapMotionStyle(gain: 1.5, scaleFrom: 0.85, turnFrom: -10, offsetFrom: CGSize(width: 0, height: -60)))
        }
        .frame(width: size, height: size)
        .padding(.trailing, size * 0.3)
    }

    private func vinyl(size: CGFloat) -> some View {
        let fade = transitions == .fade
        let diameter = (size * 0.94).rounded()
        return RecapLoop(paused: fade) { t in
            RecapVinyl(diameter: diameter)
                .rotationEffect(.degrees(fade ? 0 : RecapAnim.spin(t, period: 2.4)))
        }
        .frame(width: diameter, height: diameter)
        .shadow(color: .black.opacity(0.45), radius: 18, x: 0, y: 12)
        .recapAppear(900, RecapMotionStyle(gain: 2, offsetTo: CGSize(width: size * 0.3, height: 0)))
    }

    @ViewBuilder private func footer(_ top: RankedTrack) -> some View {
        RecapFont.hero(top.track.title)
            .recapRise(1100)
        if !top.track.artists.isEmpty {
            RecapFont.detail(RecapText.artists(top.track), lines: 1)
                .recapRise(1250)
        }
        RecapChip(text: RecapText.pair(RecapText.plays(top.plays), RecapText.minutes(Int(jsRound(top.minutes)))))
            .recapRise(1450)
    }
}

// MARK: - when you listen

/// A tick of the band: lights up after `delay` ms (growing, with full transitions).
private struct RecapBandTick: View {
    let delay: Double

    var body: some View {
        Rectangle()
            .fill(RecapStyle.text)
            .recapAppear(delay, RecapMotionStyle(gain: 1, scaleYFrom: 0.3))
    }
}

/// «When you listen the most»: a 24-hour clock (midnight on top) whose band hours light up one after the other while
/// the hand turns to the middle of the band; then the personality and its track.
struct RecapWhenCard: View {
    let data: WrappedData
    let window: CGSize

    var body: some View {
        if let band = data.personality {
            let size = min(232, (window.width * 0.58).rounded())
            RecapCard(title: SFText.t("wrapped.when.title")) {
                RecapClock(band: band, size: size)
                    .recapPop(0)
                    .accessibilityHidden(true)
            } footer: {
                footer(band)
            }
        }
    }

    @ViewBuilder private func footer(_ band: StatsBand) -> some View {
        RecapFont.hero(Wrapped.personalityName(band, translator: SFText.translator))
            .recapRise(1300)
        RecapFont.detail(SFText.t("stats.personality.\(band.rawValue).detail"))
            .recapRise(1450)
        if let track = data.bandTrack {
            RecapFont.small(SFText.t("wrapped.when.track", ["track": .string(RecapText.trackWithPlays(track))]))
                .recapRise(1650)
        }
    }
}

/// The clock face of the When card.
private struct RecapClock: View {
    let band: StatsBand
    let size: CGFloat

    private var r: CGFloat { size / 2 }

    /// Hours (0…23) of the band, also across midnight (night 23–5).
    private var hours: [Int] {
        let h = Insights.hours(band)
        var out: [Int] = []
        var x = h.from
        while x != h.to && out.count < 24 {
            out.append(x)
            x = (x + 1) % 24
        }
        return out
    }

    var body: some View {
        let lit = hours
        let handAngle = (Double(Insights.hours(band).from) + Double(lit.count) / 2) * 15
        ZStack {
            Circle().fill(Color.white.opacity(0.08))
            Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 2)
            ForEach(0..<24, id: \.self) { h in
                tick(h, order: lit.firstIndex(of: h))
            }
            labels
            hand(angle: handAngle)
            Circle().fill(RecapStyle.text).frame(width: 14, height: 14)
        }
        .frame(width: size, height: size)
    }

    private func tick(_ h: Int, order: Int?) -> some View {
        let long = h % 6 == 0
        let len: CGFloat = long ? 18 : 11
        let shape = RoundedRectangle(cornerRadius: 3, style: .continuous)
        return shape
            .fill(Color.white.opacity(0.22))
            .overlay {
                if let order { RecapBandTick(delay: 350 + Double(order) * 110) }
            }
            .clipShape(shape)
            .frame(width: long ? 5 : 4, height: len)
            .offset(y: -(r - len / 2 - 6))
            .rotationEffect(.degrees(Double(h) * 15))
    }

    private var labels: some View {
        ZStack {
            label(0).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).padding(.top, 30)
            label(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom).padding(.bottom, 30)
            label(6).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(.trailing, 30).padding(.top, r - 9)
            label(18).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.leading, 30).padding(.top, r - 9)
        }
    }

    private func label(_ h: Int) -> some View {
        let date = Calendar.current.date(from: DateComponents(year: 2000, month: 1, day: 1, hour: h)) ?? Date()
        return Text(SFText.formats.hour(date))
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(RecapStyle.soft)
    }

    /// The hand turns from midnight to the middle of the band (with full transitions, overshooting a little).
    private func hand(angle: Double) -> some View {
        let length = r * 0.6
        return RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(RecapStyle.accent)
            .frame(width: 4, height: length)
            .recapAppear(300, RecapMotionStyle(gain: 3, turnTo: angle, anchor: .bottom))
            .offset(y: -length / 2)
    }
}

// MARK: - mood

/// Wave colour and period per level: calm slow and low, charged fast and high.
private func recapMoodLook(_ level: MoodLevel) -> (color: Color, period: Double) {
    switch level {
    case .calm: return (Color(hex: 0x38E1C6), 4.2)
    case .balanced: return (Color(hex: 0xB79BFF), 2.8)
    case .charged: return (RecapStyle.accent, 1.5)
    }
}

/// The mood wave: 22 bars following a sine moving at the level's pace (still with fade).
private struct RecapMoodWave: View {
    let color: Color
    let period: Double
    let amplitude: Double
    static let bars = 22
    static let height: CGFloat = 120
    @Environment(\.musicTransitions) private var transitions

    var body: some View {
        let fade = transitions == .fade
        RecapLoop(paused: fade) { t in
            let phase = fade ? 0 : 2 * Double.pi * (t / period).truncatingRemainder(dividingBy: 1)
            HStack(alignment: .bottom, spacing: 5) {
                ForEach(0..<Self.bars, id: \.self) { i in
                    bar(i, phase: phase)
                }
            }
            .frame(height: Self.height)
        }
    }

    private func bar(_ i: Int, phase: Double) -> some View {
        let wave = 0.5 + 0.5 * sin(Double(i) * 0.55 + phase)
        return RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(color)
            .opacity(0.92)
            .frame(width: 8, height: Self.height)
            .scaleEffect(x: 1, y: 0.12 + amplitude * wave, anchor: .bottom)
    }
}

/// Mood of the year: a wave at the energy's pace (slow if calm, fast if charged) and a calm ↔ charged meter.
struct RecapMoodCard: View {
    let data: WrappedData

    var body: some View {
        if let mood = data.mood {
            let look = recapMoodLook(mood.level)
            let score = min(1, max(0, mood.score))
            RecapCard(title: SFText.t("wrapped.mood.title")) {
                RecapMoodWave(color: look.color, period: look.period, amplitude: 0.35 + 0.53 * score)
                    .accessibilityHidden(true)
                    .recapRise(150)
                RecapFont.hero(SFText.t("stats.wave.level.\(mood.level.rawValue)"))
                    .recapPop(600)
                meter(score)
                    .padding(.top, 8)
                    .recapRise(800)
            } footer: {
                RecapFont.detail(SFText.t("wrapped.mood.\(mood.level.rawValue)"))
                    .recapRise(1200)
            }
        }
    }

    private func meter(_ score: Double) -> some View {
        HStack(spacing: 10) {
            meterLabel(SFText.t("stats.mood.calm"))
            Capsule()
                .fill(Color.white.opacity(0.25))
                .frame(height: 6)
                .frame(maxWidth: .infinity)
                .overlay {
                    GeometryReader { g in
                        Circle()
                            .fill(RecapStyle.text)
                            .frame(width: 20, height: 20)
                            .recapAppear(900, .appear(from: 0.2))
                            .position(x: g.size.width * score, y: g.size.height / 2)
                    }
                }
            meterLabel(SFText.t("stats.mood.charged"))
        }
        .frame(maxWidth: .infinity)
    }

    private func meterLabel(_ text: String) -> some View {
        Text(text)
            .font(.sf(13, weight: .bold))
            .foregroundStyle(RecapStyle.soft)
    }
}

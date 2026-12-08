import NowfrogCore
import SwiftUI

// MARK: - countdown charts

/// A row of a countdown chart (artist photo or track cover).
struct RecapCountdownRow {
    enum Art { case artist(name: String, url: String?), track(url: String?) }
    let key: String
    let art: Art
    let title: String
    var subtitle: String?
    let value: String
    /// Row read by VoiceOver.
    let spoken: String
}

/// Step of the countdown: #5 appears first, #1 last (bigger, with the spring).
private let countdownStepMs = 420.0
private let countdownStartMs = 350.0
private let rowArt: CGFloat = 48

private struct RecapCountdownRowView: View {
    let row: RecapCountdownRow
    let rank: Int
    let first: Bool

    var body: some View {
        HStack(spacing: 12) {
            Text(RecapText.number(rank))
                .font(.sf(first ? 30 : 22, weight: .black))
                .foregroundStyle(first ? RecapStyle.text : RecapStyle.soft)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(width: 26)
            art
            texts
            Text(row.value)
                .font(.sf(13, weight: .bold))
                .foregroundStyle(RecapStyle.text)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, first ? 12 : 6)
        .background { if first { Color.clear.modifier(RecapChipBackground(radius: 20)) } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.spoken)
    }

    @ViewBuilder private var art: some View {
        switch row.art {
        case .artist(let name, let url): RecapAvatar(name: name, url: url, size: rowArt)
        case .track(let url): SFArtwork(url: url, size: rowArt, radius: 8)
        }
    }

    private var texts: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(row.title)
                .font(.sf(first ? 20 : 17, weight: .heavy))
                .tracking(-0.2)
                .foregroundStyle(RecapStyle.text)
                .lineLimit(1)
            if let subtitle = row.subtitle {
                Text(subtitle)
                    .font(.sf(13, weight: .medium))
                    .foregroundStyle(RecapStyle.soft)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Countdown list: rows appear from the last to the first; #1 pops in, the others slide in from the left.
private struct RecapCountdownList: View {
    let rows: [RecapCountdownRow]

    var body: some View {
        VStack(spacing: 8) {
            ForEach(rows.indices, id: \.self) { i in
                entering(RecapCountdownRowView(row: rows[i], rank: i + 1, first: i == 0), i)
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private func entering(_ row: RecapCountdownRowView, _ i: Int) -> some View {
        let delay = countdownStartMs + Double(rows.count - 1 - i) * countdownStepMs
        if i == 0 {
            row.recapPop(delay + 150)
        } else {
            row.modifier(RecapRise(delay: delay, dx: -36, dy: 0, duration: 0.48))
        }
    }
}

/// The first 5 artists, counting down from 5 to 1, with their minutes.
struct RecapTopArtistsCard: View {
    let data: WrappedData

    private var rows: [RecapCountdownRow] {
        data.artists.prefix(5).enumerated().map { i, a in
            let count = Int(jsRound(a.minutes))
            let value = SFText.t("stats.minutesShort", ["count": .number(Double(count))])
            let spoken = SFText.t("stats.rank.a11y", ["rank": .number(Double(i + 1)), "name": .string(a.name),
                                                      "value": .string(RecapText.minutes(count))])
            return RecapCountdownRow(key: a.key, art: .artist(name: a.name, url: a.artist.artworkUrl), title: a.name,
                                     value: value, spoken: spoken)
        }
    }

    var body: some View {
        RecapCard(title: SFText.t("wrapped.topArtists.title")) {
            RecapCountdownList(rows: rows)
        } footer: {
            EmptyView()
        }
    }
}

/// The first 5 tracks, counting down from 5 to 1, with their plays.
struct RecapTopTracksCard: View {
    let data: WrappedData

    private var rows: [RecapCountdownRow] {
        data.tracks.prefix(5).enumerated().map { i, r in
            let plays = RecapText.plays(r.plays)
            let artists = RecapText.artists(r.track)
            let spoken = SFText.t("stats.rank.a11y", ["rank": .number(Double(i + 1)), "name": .string(RecapText.spoken(r.track)),
                                                      "value": .string(plays)])
            return RecapCountdownRow(key: r.track.id, art: .track(url: r.track.artworkUrl), title: r.track.title,
                                     subtitle: artists.isEmpty ? nil : artists, value: plays, spoken: spoken)
        }
    }

    var body: some View {
        RecapCard(title: SFText.t("wrapped.topTracks.title")) {
            RecapCountdownList(rows: rows)
        } footer: {
            EmptyView()
        }
    }
}

// MARK: - quiz

enum RecapChoiceState: Equatable { case idle, right, wrong, dim }

/// Choice button look: light fill (lighter while pressed), the answer colour over it, a 1 pt border.
private struct RecapChoiceStyle: ButtonStyle {
    let revealed: Bool
    let tint: Color
    let lit: Double

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        let pressed = configuration.isPressed && !revealed
        configuration.label
            .padding(10)
            .padding(.trailing, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                shape.fill(pressed ? Color.white.opacity(0.26) : RecapStyle.chip)
                shape.strokeBorder(RecapStyle.chipBorder, lineWidth: 1)
                shape.fill(tint).opacity(lit * 0.92)
            }
            .clipShape(shape)
            .contentShape(shape)
    }
}

/// The picked wrong answer shakes, the right one bumps (full transitions only).
private struct RecapChoiceMotion: ViewModifier {
    let state: RecapChoiceState
    let shake: Bool
    let bump: Bool

    func body(content: Content) -> some View {
        let a: CGFloat = shake ? 1 : 0
        let b: CGFloat = bump ? 1 : 0
        content
            .keyframeAnimator(initialValue: CGFloat(0), trigger: state) { view, x in
                view.offset(x: x)
            } keyframes: { _ in
                KeyframeTrack {
                    CubicKeyframe(-10 * a, duration: 0.06)
                    CubicKeyframe(10 * a, duration: 0.09)
                    CubicKeyframe(-7 * a, duration: 0.08)
                    CubicKeyframe(5 * a, duration: 0.07)
                    CubicKeyframe(CGFloat(0), duration: 0.06)
                }
            }
            .keyframeAnimator(initialValue: CGFloat(1), trigger: state) { view, scale in
                view.scaleEffect(scale)
            } keyframes: { _ in
                KeyframeTrack {
                    SpringKeyframe(1 + 0.06 * b, duration: 0.22, spring: Spring(duration: 0.22, bounce: 0.5))
                    SpringKeyframe(CGFloat(1), duration: 0.3, spring: Spring(duration: 0.3))
                }
            }
    }
}

/// An answer: green if right, red (and shaken) if picked and wrong, faded if not picked.
private struct RecapQuizChoice: View {
    let track: Track
    let plays: Int?
    let index: Int
    let state: RecapChoiceState
    let revealed: Bool
    let onPress: () -> Void
    @Environment(\.musicTransitions) private var transitions
    @State private var lit = 0.0
    @State private var dim = 1.0

    private var marked: Bool { state == .right || state == .wrong }

    var body: some View {
        let full = transitions == .full
        let tint = state == .wrong ? RecapStyle.wrong : RecapStyle.right
        Button(action: onPress) { label }
            .buttonStyle(RecapChoiceStyle(revealed: revealed, tint: tint, lit: lit))
            .disabled(revealed)
            .accessibilityLabel(RecapText.spoken(track))
            .accessibilityAddTraits(marked ? .isSelected : [])
            .modifier(RecapChoiceMotion(state: state, shake: full && state == .wrong, bump: full && state == .right))
            .opacity(dim)
            .recapRise(350 + Double(index) * 140)
            .onChange(of: state, initial: true) { _, new in light(new) }
    }

    private var label: some View {
        HStack(spacing: 12) {
            SFArtwork(url: track.artworkUrl, size: 52, radius: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.sf(17, weight: .heavy))
                    .foregroundStyle(RecapStyle.text)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.sf(13, weight: .medium))
                    .foregroundStyle(RecapStyle.soft)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if marked {
                Image(systemName: state == .right ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(RecapStyle.text)
            }
        }
    }

    /// After the answer each track shows its plays.
    private var subtitle: String {
        let artists = RecapText.artists(track)
        guard revealed, let plays else { return artists }
        return RecapText.pair(artists.isEmpty ? track.title : artists, RecapText.plays(plays))
    }

    private func light(_ s: RecapChoiceState) {
        if s == .right || s == .wrong {
            withAnimation(StatsMotion.inOutQuad(0.26)) { lit = 1 }
        }
        if s == .dim {
            withAnimation(StatsMotion.inOutQuad(0.32)) { dim = 0.38 }
        }
    }
}

/// Quiz «Guess your #1 song»: three buttons (the first 3 tracks shuffled with the opening's seed). On a tap the right
/// one turns green, the picked one red if wrong, the others fade, and the story gets `answer` (the solution stays for
/// the reveal time, with the #1 playing). Coming back to a solved quiz (`answered`) shows the solution without asking
/// again. After the answer every track shows its plays.
struct RecapQuizCard: View {
    let data: WrappedData
    let seed: UInt32
    let answered: Bool
    let onAnswer: () -> Void
    @State private var picked: String?

    private var rightId: String? { data.tracks.first?.track.id }
    private var revealed: Bool { answered || picked != nil }

    private var feedback: String? {
        guard revealed else { return nil }
        guard let picked else { return SFText.t("wrapped.quiz.solved") }
        return SFText.t(picked == rightId ? "wrapped.quiz.right" : "wrapped.quiz.wrong")
    }

    var body: some View {
        let choices = Wrapped.quizChoices(data.tracks, seed: seed)
        VStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 0) {
                RecapTitle(text: SFText.t("wrapped.quiz.title"))
                Text(SFText.t("wrapped.quiz.subtitle"))
                    .font(.sf(16, weight: .semibold))
                    .foregroundStyle(RecapStyle.soft)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
                    .recapRise(150)
            }
            .allowsHitTesting(false)
            VStack(spacing: 12) {
                ForEach(choices.indices, id: \.self) { i in
                    choice(choices[i], i)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            feedbackView
                .padding(.bottom, 4)
                .allowsHitTesting(false)
        }
        .padding(.top, 6)
        .onChange(of: feedback) { _, text in
            // SF accessibilityLiveRegion="polite"
            if let text { AccessibilityNotification.Announcement(text).post() }
        }
    }

    private func choice(_ track: Track, _ i: Int) -> some View {
        let plays = data.tracks.first(where: { $0.track.id == track.id })?.plays
        return RecapQuizChoice(track: track, plays: plays, index: i, state: state(of: track.id), revealed: revealed) {
            pick(track.id)
        }
    }

    @ViewBuilder private var feedbackView: some View {
        ZStack {
            if let feedback {
                Text(feedback)
                    .font(.sf(22, weight: .black))
                    .tracking(-0.4)
                    .foregroundStyle(RecapStyle.text)
                    .multilineTextAlignment(.center)
                    .id(feedback)
                    .recapPop(150)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func state(of id: String) -> RecapChoiceState {
        guard revealed else { return .idle }
        if id == rightId { return .right }
        return id == picked ? .wrong : .dim
    }

    private func pick(_ id: String) {
        guard !revealed else { return }
        picked = id
        onAnswer()
    }
}

import NowfrogCore
import SwiftUI

/// Your musical mood (SF `ui/stats/MoodCard.tsx`): the phrase («Quiet mornings, charged evenings») and the wave of the
/// tracks' energy over the day or the week (two-item picker), from «Calm» to «Charged». With few analysed tracks
/// (`mood == nil`) a kind sentence instead of the wave. Below, «Listening by mood»: the YouTube Music moods the plays
/// started from, with their minutes; without rows that part is missing.
struct StatsMoodCard: View {
    let mood: StatsMood?
    let moods: [MoodListening]
    @State private var span: Span = .day

    enum Span: String, Hashable, CaseIterable {
        case day, week

        var label: String { SFText.t(self == .day ? "stats.mood.day" : "stats.mood.week") }
    }

    /// Moods shown in «Listening by mood» (the most listened).
    static let moodsShown = 5

    var body: some View {
        StatsGlassCard(title: SFText.t("stats.mood.title")) {
            if let mood {
                wave(mood)
            } else {
                Text(SFText.t("stats.mood.notEnough", ["count": .number(Double(Insights.moodMinTracks))]))
                    .font(.sf(15))
                    .lineSpacing(2)
                    .foregroundStyle(StatsColors.soft)
                    .padding(.vertical, 8)
            }
            let shown = Array(moods.prefix(Self.moodsShown))
            if !shown.isEmpty { StatsMoodList(moods: shown).padding(.top, 6) }
        }
    }

    @ViewBuilder private func wave(_ mood: StatsMood) -> some View {
        let values = span == .day ? mood.day : mood.week
        let points = Self.wavePoints(span, values.count)
        Text(mood.phrase)
            .font(.sf(20, weight: .bold))
            .tracking(-0.3)
            .foregroundStyle(StatsColors.text)
        Picker(SFText.t("stats.mood.picker"), selection: $span) {
            ForEach(Span.allCases, id: \.self) { s in Text(s.label).tag(s) }
        }
        .pickerStyle(.segmented)
        .frame(height: 34)
        .accessibilityLabel(SFText.t("stats.mood.picker"))
        // keyed by span: changing item the wave enters and rises again
        StatsEnergyWave(values: values, labels: points.labels, names: points.names)
            .id(span)
    }

    /// Point labels and names: whole hours for the day, weekdays for the week.
    static func wavePoints(_ span: Span, _ count: Int) -> (labels: [String], names: [String]) {
        if span == .day {
            let labels = (0..<count).map { RadialClock.hourText($0) }
            return (labels, labels)
        }
        let formats = SFText.formats
        let days = (0..<count).map { StatsTime.weekdayDate($0) }
        return (days.map { formats.weekdayNarrow($0) }, days.map { formats.weekday($0) })
    }
}

/// «Listening by mood»: title, minutes and a bar in proportion to the most listened mood.
private struct StatsMoodList: View {
    let moods: [MoodListening]

    var body: some View {
        let most = max(moods.map(\.minutes).max() ?? 0, 0)
        VStack(alignment: .leading, spacing: 10) {
            Text(SFText.t("stats.moods.title"))
                .font(.sf(13, weight: .semibold))
                .foregroundStyle(StatsColors.secondary)
                .accessibilityAddTraits(.isHeader)
            ForEach(moods, id: \.params) { m in
                StatsMoodRow(mood: m, share: most > 0 ? m.minutes / most : 0)
            }
        }
    }
}

private struct StatsMoodRow: View {
    let mood: MoodListening
    let share: Double

    var body: some View {
        let title = moodTitle(mood.title, SFText.resolved.language)
        let minutes = SFParam.number(jsRound(mood.minutes))
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(title)
                    .font(.sf(15, weight: .semibold))
                    .foregroundStyle(StatsColors.text)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(SFText.t("stats.minutesShort", ["count": minutes]))
                    .font(.sf(13, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(StatsColors.secondary)
            }
            GeometryReader { geo in
                Capsule()
                    .fill(StatsColors.accent)
                    .frame(width: geo.size.width * CGFloat(min(1, max(0, share))))
            }
            .frame(height: 6)
            .background(StatsColors.fill, in: Capsule())
            .clipShape(Capsule())
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SFText.t("stats.moods.a11y", ["mood": .string(title),
                                                          "minutes": .string(SFText.t("duration.minutes", ["count": minutes]))]))
    }
}

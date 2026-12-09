import NowfrogCore
import SwiftUI

/// Period row, minutes card, rankings and «When you listen» (SF `PeriodContent`): each enters in cascade when the
/// period changes (keyed by the period). The arrows follow the requested period (`canBack`/`canForward`), which during
/// a change is not the shown one yet.
struct StatsPeriodContent: View {
    let page: StatsCore
    let now: Date
    let ui: MusicUI
    let canBack: Bool
    let canForward: Bool
    let onShift: (Int) -> Void

    private var key: String { page.period.key }
    private var empty: Bool { page.totals.minutes == 0 }

    var body: some View {
        StatsPeriodRow(page: page, now: now, canBack: canBack, canForward: canForward, onShift: onShift)
            .statsEnter(0)
            .id("period:\(key)")
        StatsMinutesCard(page: page, now: now, empty: empty)
            .statsEnter(1)
            .id("minutes:\(key)")
        // rankings (first part): artists and albums by minutes, tracks by plays; empty = no card
        if !page.top.artists.isEmpty {
            StatsRankingCard(title: SFText.t("stats.topArtists"), items: .artists(page.top.artists), ui: ui)
                .statsEnter(2)
                .id("artists:\(key)")
        }
        if !page.top.tracks.isEmpty {
            StatsRankingCard(title: SFText.t("stats.topTracks"), items: .tracks(page.top.tracks), ui: ui)
                .statsEnter(3)
                .id("tracks:\(key)")
        }
        if !page.top.albums.isEmpty {
            StatsRankingCard(title: SFText.t("stats.topAlbums"), items: .albums(page.top.albums), ui: ui)
                .statsEnter(4)
                .id("albums:\(key)")
        }
        // When you listen: not there without plays in the period (the minutes card already says it is empty)
        if !empty {
            StatsClockCard(page: page)
                .statsEnter(5)
                .id("clock:\(key)")
        }
    }
}

/// Arrows and period title with «since …»; without an arrow its space stays, so the title does not move.
private struct StatsPeriodRow: View {
    let page: StatsCore
    let now: Date
    let canBack: Bool
    let canForward: Bool
    let onShift: (Int) -> Void

    private var since: String? {
        guard let since = page.since else { return nil }
        let cal = Calendar.current
        let withYear = cal.component(.year, from: since) != cal.component(.year, from: now)
        return SFText.t("stats.since", ["date": .string(SFText.formats.dayMonth(since, withYear: withYear))])
    }

    var body: some View {
        HStack(spacing: 8) {
            StatsArrowButton(symbol: "chevron.left", label: SFText.t("stats.period.previous"), visible: canBack) { onShift(-1) }
            VStack(spacing: 2) {
                Text(page.label)
                    .font(.sf(20, weight: .bold))
                    .tracking(-0.3)
                    .foregroundStyle(StatsColors.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityAddTraits(.isHeader)
                if let since {
                    Text(since).font(.sf(13, weight: .semibold)).foregroundStyle(StatsColors.secondary)
                }
            }
            .frame(maxWidth: .infinity)
            StatsArrowButton(symbol: "chevron.right", label: SFText.t("stats.period.next"), visible: canForward) { onShift(1) }
        }
    }
}

/// Period arrow, 36 pt; hidden = an empty space of the same size.
private struct StatsArrowButton: View {
    let symbol: String
    let label: String
    let visible: Bool
    let action: () -> Void

    static let side: CGFloat = 36

    var body: some View {
        if visible {
            Button(action: action) {
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(StatsColors.text)
                    .frame(width: Self.side, height: Self.side)
                    .contentShape(Rectangle().inset(by: -8))
            }
            .buttonStyle(PressOpacityStyle(pressed: 0.6))
            .accessibilityLabel(label)
        } else {
            Color.clear.frame(width: Self.side, height: Self.side)
        }
    }
}

/// Comparison texts per period kind: [current period, past period]. «on last month» for ▲/▼, «last month» for «Same as …».
private enum StatsDelta {
    static func vsKey(_ kind: StatsPeriodKind, current: Bool) -> String {
        switch kind {
        case .week: current ? "stats.delta.vs.lastWeek" : "stats.delta.vs.weekBefore"
        case .month: current ? "stats.delta.vs.lastMonth" : "stats.delta.vs.monthBefore"
        case .year, .all: current ? "stats.delta.vs.lastYear" : "stats.delta.vs.yearBefore"
        }
    }

    static func asKey(_ kind: StatsPeriodKind, current: Bool) -> String {
        switch kind {
        case .week: current ? "stats.delta.as.lastWeek" : "stats.delta.as.weekBefore"
        case .month: current ? "stats.delta.as.lastMonth" : "stats.delta.as.monthBefore"
        case .year, .all: current ? "stats.delta.as.lastYear" : "stats.delta.as.yearBefore"
        }
    }

    /// «▲ 12% on last month», «Same as last month»; nil without a comparison (All Time, or nothing before).
    static func text(_ page: StatsCore, now: Date) -> String? {
        guard let delta = page.delta, page.period.kind != .all else { return nil }
        let current = StatsTime.isCurrent(page.period, now: now)
        let pct = abs(delta)
        if pct == 0 {
            return SFText.t("stats.delta.same", ["period": .string(SFText.t(asKey(page.period.kind, current: current)))])
        }
        return SFText.t(delta > 0 ? "stats.delta.up" : "stats.delta.down",
                        ["pct": .number(Double(pct)), "period": .string(SFText.t(vsKey(page.period.kind, current: current)))])
    }
}

/// Minutes chart bars and names (SF `chartBars`, `barName`, `weekdayBars`).
enum StatsBars {
    private static func minutesText(_ m: Double) -> String {
        SFText.t("duration.shortMinutes", ["minutes": .number(jsRound(m))])
    }

    /// Full name of a bar (bubble and VoiceOver): «Monday 16 November», «November», «2026».
    static func name(_ bar: StatsBar) -> String {
        let parts = bar.key.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return bar.label }
        if parts[0] == "day", let day = Int64(parts[1]) {
            return SFText.formats.longDate(StatsTime.dayToDate(day))
        }
        if parts[0] == "month" {
            let ym = parts[1].split(separator: "-").compactMap { Int($0) }
            if ym.count == 2, let d = Calendar.current.date(from: DateComponents(year: ym[0], month: ym[1], day: 1)) {
                return SFText.formats.month(d, withYear: false)
            }
        }
        return bar.label
    }

    static func chart(_ bars: [StatsBar]) -> [ChartBar] {
        bars.map { b in
            ChartBar(key: b.key, label: b.label, name: name(b), value: b.minutes, valueText: minutesText(b.minutes))
        }
    }

    /// Minutes per weekday (Monday = 0): initial under the axis, full name in the bubble.
    static func weekdays(_ minutes: [Double]) -> [ChartBar] {
        let formats = SFText.formats
        return minutes.enumerated().map { i, m in
            let d = StatsTime.weekdayDate(i)
            return ChartBar(key: "weekday:\(i)", label: formats.weekdayNarrow(d), name: formats.weekday(d), value: m,
                            valueText: minutesText(m))
        }
    }

    /// Title of the minutes chart (VoiceOver) per period kind: days, months or years.
    static func title(_ kind: StatsPeriodKind) -> String {
        switch kind {
        case .week, .month: SFText.t("stats.minutes.byDay")
        case .year: SFText.t("stats.minutes.byMonth")
        case .all: SFText.t("stats.minutes.byYear")
        }
    }
}

/// Minutes card: number counting up to the total, the comparison and the bar chart (gap 12).
private struct StatsMinutesCard: View {
    let page: StatsCore
    let now: Date
    let empty: Bool

    var body: some View {
        let delta = empty ? nil : StatsDelta.text(page, now: now)
        StatsGlassCard(title: nil, spacing: 12) {
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(SFText.t("stats.minutes.title"))
                        .font(.sf(12, weight: .semibold))
                        .foregroundStyle(StatsColors.secondary)
                    AnimatedNumber(value: jsRound(page.totals.minutes))
                        .font(.sf(40, weight: .heavy))
                        .tracking(-1.2)
                        .foregroundStyle(StatsColors.text)
                }
                .layoutPriority(1)
                Spacer(minLength: 0)
                if let delta {
                    Text(delta)
                        .font(.sf(13, weight: .semibold))
                        .foregroundStyle(StatsColors.soft)
                        .multilineTextAlignment(.trailing)
                        .padding(.bottom, 8)
                }
            }
            if empty {
                Text(SFText.t("stats.empty"))
                    .font(.sf(15))
                    .foregroundStyle(StatsColors.secondary)
                    .padding(.vertical, 12)
            } else {
                BarChart(bars: StatsBars.chart(page.bars), highlightMax: true, title: StatsBars.title(page.period.kind))
            }
        }
    }
}

/// «When you listen»: personality, the 24-hour clock and minutes per weekday.
private struct StatsClockCard: View {
    let page: StatsCore

    var body: some View {
        StatsGlassCard(title: SFText.t("stats.clock.title")) {
            if let band = page.personality {
                StatsPersonality(band: band)
            }
            RadialClock(minutesByHour: page.clock)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
            BarChart(bars: StatsBars.weekdays(page.weekdays), highlightMax: true, title: SFText.t("stats.weekdays.title"))
        }
    }
}

/// Listening personality (band with the most minutes): «Night owl», «You listen mostly at night».
private struct StatsPersonality: View {
    let band: StatsBand

    private var keys: (name: String, detail: String) {
        switch band {
        case .morning: ("stats.personality.morning", "stats.personality.morning.detail")
        case .afternoon: ("stats.personality.afternoon", "stats.personality.afternoon.detail")
        case .evening: ("stats.personality.evening", "stats.personality.evening.detail")
        case .night: ("stats.personality.night", "stats.personality.night.detail")
        }
    }

    var body: some View {
        let name = SFText.t(keys.name)
        let detail = SFText.t(keys.detail)
        VStack(alignment: .leading, spacing: 0) {
            Text(name)
                .font(.sf(20, weight: .bold))
                .tracking(-0.3)
                .foregroundStyle(StatsColors.accent)
            Text(detail)
                .font(.sf(13, weight: .semibold))
                .foregroundStyle(StatsColors.soft)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SFText.t("stats.personality.a11y", ["name": .string(name), "detail": .string(detail)]))
    }
}

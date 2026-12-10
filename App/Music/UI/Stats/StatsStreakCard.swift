import NowfrogCore
import SwiftUI

/// Streak (SF `ui/stats/StreakCard.tsx`): today's rings (plays, minutes and songs on `Insights.ringGoals`, like Apple
/// Watch's), the days in a row with at least one play and the record, with the legend of the three goals. The rings
/// fill one after the other; with fade transitions they appear already full, fading in.
struct StatsStreakCard: View {
    let streak: StatsStreak
    // the core rings (fractions of the goals); the view is `StatsRingsView`
    let rings: StatsRings

    private var goals: [String] {
        let g = Insights.ringGoals
        return [SFText.t("stats.plays", ["count": .number(g.plays)]),
                SFText.t("stats.minutesShort", ["count": .number(g.minutes)]),
                SFText.t("common.trackCount", ["count": .number(g.tracks)])]
    }

    var body: some View {
        StatsGlassCard(title: SFText.t("stats.streak.title")) {
            HStack(spacing: 16) {
                StatsRingsView(plays: rings.plays, minutes: rings.minutes, tracks: rings.tracks)
                texts.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var texts: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(SFText.t("stats.streak.current", ["count": .number(Double(streak.current))]))
                .font(.sf(20, weight: .bold))
                .tracking(-0.3)
                .foregroundStyle(StatsColors.text)
            Text(SFText.t("stats.streak.best", ["count": .number(Double(streak.best))]))
                .font(.sf(14, weight: .semibold))
                .foregroundStyle(StatsColors.soft)
            legend.padding(.top, 8)
        }
    }

    private var legend: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(SFText.t("stats.streak.goals"))
                .font(.sf(13, weight: .semibold))
                .foregroundStyle(StatsColors.secondary)
            ForEach(Array(goals.enumerated()), id: \.offset) { i, goal in
                HStack(spacing: 6) {
                    Circle().fill(StatsRingsView.colors[i]).frame(width: 8, height: 8)
                    Text(goal).font(.sf(13)).foregroundStyle(StatsColors.soft).lineLimit(1)
                }
            }
        }
    }
}

/// Colour of each milestone kind on the page's dark background (symbol, badge and bar; the symbol is the Profile
/// board's). Hours, plays and days in a row have the rings' colours; the others light tints readable on dark.
enum StatsMilestoneColors {
    static func color(_ kind: MilestoneKind) -> Color {
        switch kind {
        case .hours: StatsRingsView.colors[1]
        case .plays: StatsRingsView.colors[0]
        case .streak: StatsRingsView.colors[2]
        case .artists: Color(hex: 0xFF9F0A)
        case .tracks: Color(hex: 0x64D2FF)
        case .likes: Color(hex: 0xFF375F)
        case .playlists: Color(hex: 0x30D158)
        case .night: Color(hex: 0xBF5AF2)
        case .fan: Color(hex: 0xFFD60A)
        case .explorer: Color(hex: 0xAC8E68)
        case .album: Color(hex: 0x7D7AFF)
        }
    }
}

/// Milestones, the same as the Profile board (`medals`, loadMilestoneBoard): for every reached kind its highest step as
/// a badge, most important first; then the next step of every kind, in catalogue order, with a progress bar. Bars fill
/// like the rings; with fade transitions they are at their value at once.
struct StatsMilestonesCard: View {
    let medals: [BoardMedal]
    /// nowfrog: opens the Milestones page (history and what is next).
    var open: (() -> Void)?

    private var reached: [Milestone] { medals.compactMap(\.top) }

    /// Next step of a kind with the progress towards it.
    private struct Step: Identifiable {
        let milestone: Milestone
        let progress: Double
        var id: String { milestone.key }
    }

    private var steps: [Step] {
        MilestoneKind.allCases.compactMap { kind in
            guard let medal = medals.first(where: { $0.kind == kind }), let n = medal.next else { return nil }
            return Step(milestone: n.milestone, progress: medal.progress)
        }
    }

    var body: some View {
        let reached = self.reached
        let next = steps
        StatsGlassCard(title: SFText.t("stats.milestones.title")) {
            if !reached.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    caption("stats.milestones.reached")
                    StatsBadgeFlow(spacing: 8) {
                        ForEach(reached, id: \.key) { m in StatsMilestoneBadge(milestone: m) }
                    }
                }
            }
            if !next.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    caption("stats.milestones.next")
                    ForEach(Array(next.enumerated()), id: \.element.id) { i, n in
                        StatsNextMilestone(milestone: n.milestone, progress: n.progress, index: i)
                    }
                }
            }
            if let open {
                Button(action: open) {
                    HStack(spacing: 4) {
                        Text(SFText.t("milestones.all")).font(.sf(14, weight: .semibold))
                        Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(StatsColors.text)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressOpacityStyle(pressed: 0.5))
            }
        }
    }

    private func caption(_ key: String) -> some View {
        Text(SFText.t(key))
            .font(.sf(13, weight: .semibold))
            .foregroundStyle(StatsColors.secondary)
            .accessibilityAddTraits(.isHeader)
    }
}

private func statsMilestoneName(_ m: Milestone) -> String {
    Milestones.milestoneName(m, translator: SFText.translator)
}

private struct StatsMilestoneBadge: View {
    let milestone: Milestone

    var body: some View {
        let color = StatsMilestoneColors.color(milestone.kind)
        HStack(spacing: 5) {
            Image(systemName: MilestoneMedal.symbol(milestone.kind))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(color)
            Text(statsMilestoneName(milestone))
                .font(.sf(13, weight: .semibold))
                .foregroundStyle(StatsColors.text)
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 10)
        .background(color.opacity(0.2), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// Next milestone of a kind: name, «42 of 100» and the bar filling up to there. `progress` 0…1 is the value now
/// divided by the step (for the streak the current one, from which it starts again).
private struct StatsNextMilestone: View {
    let milestone: Milestone
    let progress: Double
    let index: Int
    @Environment(\.musicTransitions) private var transitions
    @State private var shown: Double?

    private var progressText: String {
        let value = progress * Double(milestone.value)
        // hours with one decimal («1.5 of 10»), rounded down: «10 of 10» is never read before getting there (the small
        // margin keeps 0.42 × 100 from becoming 41)
        let shownValue = milestone.kind == .hours ? (value * 10 + 1e-9).rounded(.down) / 10 : (value + 1e-9).rounded(.down)
        return SFText.t("stats.milestones.progress", ["value": .number(shownValue), "goal": .number(Double(milestone.value))])
    }

    var body: some View {
        let color = StatsMilestoneColors.color(milestone.kind)
        let name = statsMilestoneName(milestone)
        let text = progressText
        let p = shown ?? (transitions == .fade ? progress : 0)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: MilestoneMedal.symbol(milestone.kind))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(color)
                Text(name)
                    .font(.sf(15, weight: .semibold))
                    .foregroundStyle(StatsColors.text)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(text)
                    .font(.sf(13, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(StatsColors.secondary)
            }
            Capsule()
                .fill(color)
                .scaleEffect(x: CGFloat(min(1, max(0, p))), y: 1, anchor: .leading)
                .frame(height: 6)
                .background(color.opacity(0.2), in: Capsule())
                .clipShape(Capsule())
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SFText.t("stats.milestones.a11y", ["milestone": .string(name), "progress": .string(text)]))
        .onChange(of: progress, initial: true) { _, new in fill(to: new) }
    }

    private func fill(to new: Double) {
        if transitions == .fade {
            shown = new
        } else {
            let delay = Double(index) * StatsMotion.stagger * 3
            withAnimation(StatsMotion.ring.delay(delay)) { shown = new }
        }
    }
}

/// Badges wrapping onto new lines (SF `flexWrap: 'wrap'`).
struct StatsBadgeFlow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for i in row.items {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var items: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(.unspecified)
            let needed = row.items.isEmpty ? size.width : row.width + spacing + size.width
            if !row.items.isEmpty && needed > width {
                rows.append(row)
                row = Row()
            }
            row.width = row.items.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.items.append(i)
        }
        if !row.items.isEmpty { rows.append(row) }
        return rows
    }
}

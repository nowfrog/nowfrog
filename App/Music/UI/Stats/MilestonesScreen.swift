import NowfrogCore
import SwiftUI

/// nowfrog: what milestones are, every milestone reached (newest first, with its date and what it means) and the next
/// step of every kind with its progress. Opened from the Profile and Stats boards and from the celebration.
@MainActor
@Observable
final class MilestonesModel {
    private(set) var history: [MilestoneHistoryEntry]?
    private(set) var medals: [BoardMedal] = []
    @ObservationIgnored private var loadedVersion: Int?

    func load(_ library: MusicLibrary, version: Int) async {
        guard version != loadedVersion else { return }
        async let historyResult = Self.readHistory(library)
        async let boardResult = Self.readBoard(library, Date())
        let h = await historyResult
        let b = await boardResult
        if let h { history = h }
        if let b { medals = b }
        if h != nil, b != nil, !Task.isCancelled { loadedVersion = version }
    }

    nonisolated private static func readHistory(_ library: MusicLibrary) async -> [MilestoneHistoryEntry]? {
        try? await MilestoneHistory.load(library)
    }

    nonisolated private static func readBoard(_ library: MusicLibrary, _ now: Date) async -> [BoardMedal]? {
        try? await ProfileExtrasLoader.loadMilestoneBoard(library.stats, library: library, now: now)
    }
}

struct MilestonesScreen: View {
    let ui: MusicUI
    @Environment(\.colorScheme) private var scheme
    @State private var model = MilestonesModel()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text(SFText.t("milestones.intro"))
                    .font(.sf(15))
                    .foregroundStyle(SFTheme.secondaryText(scheme))
                    .fixedSize(horizontal: false, vertical: true)
                let upcoming = model.medals.filter { $0.next != nil }
                if !upcoming.isEmpty {
                    section(SFText.t("stats.milestones.next")) {
                        ForEach(upcoming, id: \.kind) { MilestoneNextRow(medal: $0) }
                    }
                }
                if let history = model.history {
                    let reachedTitle = SFText.t("stats.milestones.reached")
                    if history.isEmpty {
                        section(reachedTitle) {
                            Text(SFText.t("milestones.empty"))
                                .font(.sf(15))
                                .foregroundStyle(SFTheme.secondaryText(scheme))
                        }
                    } else {
                        let count = SFText.t("profile.medals.count", ["count": .number(Double(history.count)),
                                                                       "total": .number(Double(Self.stepCount))])
                        section(reachedTitle, trailing: count) {
                            ForEach(history) { MilestoneHistoryRow(entry: $0) }
                        }
                    }
                }
            }
            .padding(.horizontal, SFTheme.contentMargin)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .background(SFTheme.background(scheme))
        .navigationTitle(SFText.t("stats.milestones.title"))
        .task(id: ui.version) { await model.load(ui.music.library, version: ui.version) }
    }

    /// Every step of every kind.
    private static var stepCount: Int { MilestoneKind.allCases.reduce(0) { $0 + Milestones.steps($1).count } }

    private func section<Content: View>(_ title: String, trailing: String? = nil, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(title)
                    .font(.sf(17, weight: .bold))
                    .foregroundStyle(SFTheme.text(scheme))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if let trailing {
                    Text(trailing)
                        .font(.sf(15, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(SFTheme.secondaryText(scheme))
                }
            }
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SFTheme.fill(scheme), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

/// What a kind of milestone counts («Hours of music listened, ever»).
func milestoneKindExplanation(_ kind: MilestoneKind) -> String { SFText.t("milestones.kind.\(kind.rawValue)") }

/// Small medal: the kind's face when reached, grey otherwise.
private struct MilestoneSmallMedal: View {
    let kind: MilestoneKind
    let reached: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            if reached {
                MedalFace(kind: kind, glow: 8)
            } else {
                Circle().fill(SFTheme.fill(scheme))
            }
            Image(systemName: MilestoneMedal.symbol(kind))
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(reached ? Color.white : SFTheme.secondaryText(scheme))
        }
        .frame(width: 44, height: 44)
        .accessibilityHidden(true)
    }
}

/// A reached milestone: «1,000 plays», what it counts and when it was reached.
private struct MilestoneHistoryRow: View {
    let entry: MilestoneHistoryEntry
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let m = entry.milestone
        let name = Milestones.milestoneName(m, translator: SFText.translator)
        let when = Self.dateText(entry.reachedAt)
        HStack(alignment: .top, spacing: 12) {
            MilestoneSmallMedal(kind: m.kind, reached: true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.sf(16, weight: .semibold))
                    .foregroundStyle(SFTheme.text(scheme))
                Text(milestoneKindExplanation(m.kind))
                    .font(.sf(13))
                    .foregroundStyle(SFTheme.secondaryText(scheme))
                Text(when)
                    .font(.sf(13, weight: .medium))
                    .foregroundStyle(SFTheme.secondaryText(scheme))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    static func dateText(_ at: Int64?) -> String {
        guard let at else { return SFText.t("milestones.unknownDate") }
        let date = Date(timeIntervalSince1970: Double(at) / 1000)
        let text = SFText.translator.formats(timeZone: .current).dayMonth(date, withYear: true)
        return SFText.t("milestones.reachedOn", ["date": .string(text)])
    }
}

/// The next step of a kind: name, what it counts, the bar and «42 of 100 · 58 plays to go».
private struct MilestoneNextRow: View {
    let medal: BoardMedal
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let next = medal.next {
            let tr = SFText.translator
            let color = medal.top != nil ? MilestoneMedal.colors(medal.kind).from : SFTheme.secondaryText(scheme)
            HStack(alignment: .top, spacing: 12) {
                MilestoneSmallMedal(kind: medal.kind, reached: medal.top != nil)
                VStack(alignment: .leading, spacing: 4) {
                    Text(Milestones.milestoneName(next.milestone, translator: tr))
                        .font(.sf(16, weight: .semibold))
                        .foregroundStyle(SFTheme.text(scheme))
                    Text(milestoneKindExplanation(medal.kind))
                        .font(.sf(13))
                        .foregroundStyle(SFTheme.secondaryText(scheme))
                    ProgressView(value: min(1, max(0, medal.progress)))
                        .tint(color)
                        .padding(.top, 2)
                    Text(progressText(next))
                        .font(.sf(12))
                        .monospacedDigit()
                        .foregroundStyle(SFTheme.secondaryText(scheme))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func progressText(_ next: NextMilestone) -> String {
        let goal = Double(next.milestone.value)
        let value = medal.progress * goal
        let shown = next.milestone.kind == .hours ? (value * 10 + 1e-9).rounded(.down) / 10 : (value + 1e-9).rounded(.down)
        let of = SFText.t("stats.milestones.progress", ["value": .number(shown), "goal": .number(goal)])
        return "\(of) · \(ProfileExtrasLoader.milestoneMissingText(next, translator: SFText.translator))"
    }
}

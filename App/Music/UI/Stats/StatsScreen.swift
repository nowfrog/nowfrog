import NowfrogCore
import SwiftUI

/// Stats (SF `app/(tabs)/(home,library,search,radio)/stats.tsx`, mockup Stats.dc.html): always dark, over the aurora of
/// the period's colours (the covers of the most played tracks; still without aurora movement or out of focus, absent
/// when the aurora is off: background #0B0B0F). Picker Week · Month · Year · All, period row with the arrows (back only
/// with plays before, forward only up to the current period, none on All) and «since …» with the first play, minutes
/// card counting up to the total with the comparison and the bar chart, then the rankings (top artists, tracks,
/// albums) and «When you listen» (personality, 24-hour clock and minutes per weekday). Changing period the content
/// enters again in cascade (period key); with fade transitions only fades.
/// The page arrives in two steps (`StatsScreenModel`): the second part (mood, Discovery, Your artists, Most skipped,
/// streak and milestones) appears later, fading in, and keeps its height while the next period's arrives. Back in the
/// foreground and at local midnight it reads again, and whoever was looking at the current period moves to the new
/// one. Out of focus (a page opened above) it does not read: once back, only if needed. Changing period the previous
/// content stays until the new one arrives.
struct StatsScreen: View {
    let ui: MusicUI
    @State private var model: StatsScreenModel
    @State private var kind: StatsPeriodKind = .month
    /// Past period chosen with the arrows; nil = the current period (it follows the clock: new week, new day).
    @State private var past: StatsPeriod?
    /// Time of the last check: changes back in the foreground and at midnight.
    @State private var now = Date()
    @State private var focused = false
    /// Aurora colours: the last ones stay while the new period arrives (the background does not go out at every change).
    @State private var colors: [String]?
    /// Height of the second part: kept while the next period's arrives (no jumps).
    @State private var laterHeight: CGFloat = 0
    @State private var retries = 0
    @Environment(\.musicEffects) private var effects
    @Environment(\.scenePhase) private var scenePhase

    init(ui: MusicUI) {
        self.ui = ui
        _model = State(initialValue: StatsScreenModel(library: ui.music.library))
    }

    /// Period shown at opening (mockup: Month).
    static let defaultKind: StatsPeriodKind = .month

    /// Current period of the kind (All Time is recomputed by the loader from the first play).
    static func currentPeriod(_ kind: StatsPeriodKind, _ now: Date) -> StatsPeriod {
        kind == .all ? StatsTime.allTime(nil, now: now) : StatsTime.periodAt(kind, now)
    }

    private var requested: StatsPeriod { past ?? Self.currentPeriod(kind, now) }

    /// What the page read depends on: requested period, clock, library changes, retries.
    private var pageKey: String {
        "\(requested.key)|\(now.timeIntervalSince1970)|\(ui.version)|\(retries)"
    }

    private var boardKey: String { "\(now.timeIntervalSince1970)|\(ui.version)|\(retries)" }

    var body: some View {
        ScrollView {
            content
        }
        .background { backdrop }
        .environment(\.colorScheme, .dark)
        .environment(\.statsFocused, focused)
        .tint(StatsColors.accent)
        .navigationTitle(SFText.t("stats.title"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .onAppear { focused = true }
        .onDisappear { focused = false }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { now = Date() }
        }
        .onChange(of: model.core?.core.colors, initial: true) { _, new in
            if let new { colors = new }
        }
        .task(id: StatsLoadID(key: pageKey, focused: focused)) {
            guard focused else { return }
            await model.loadPage(requested, key: pageKey)
        }
        .task(id: StatsLoadID(key: boardKey, focused: focused)) {
            guard focused else { return }
            await model.loadBoard(key: boardKey)
        }
        .task(id: now) { await waitForMidnight() }
    }

    private var content: some View {
        VStack(spacing: 14) {
            StatsPeriodPicker(kind: kindBinding)
            main
            later
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 32)
    }

    private var kindBinding: Binding<StatsPeriodKind> {
        Binding(get: { kind }, set: { new in
            kind = new
            past = nil
        })
    }

    /// Changing period the previous content stays until the new one arrives; the cascade starts with the new key.
    @ViewBuilder private var main: some View {
        if let result = model.core {
            let firstPlay = result.core.firstPlay
            StatsPeriodContent(page: result.core, now: result.now, ui: ui,
                               canBack: canShift(-1, firstPlay), canForward: canShift(1, firstPlay),
                               onShift: { shift($0) })
        } else if model.coreFailed {
            VStack(spacing: 4) {
                Text(SFText.t("stats.readError"))
                    .font(.sf(16, weight: .semibold))
                    .foregroundStyle(StatsColors.text)
                    .multilineTextAlignment(.center)
                StatsRetryButton { retries += 1 }
            }
            .frame(maxWidth: .infinity, minHeight: 160)
        } else {
            StatsLoadingIndicator()
        }
    }

    /// Second part: only the shown period's; while the new one arrives its space stays.
    @ViewBuilder private var later: some View {
        if let page = model.core?.core, let shown = model.insights, shown.periodKey == page.period.key {
            StatsLaterSection(insights: shown.insights, board: model.board, ui: ui)
                .modifier(StatsFadeIn())
                .id("insights:\(page.period.key)")
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { laterHeight = $0 }
        } else if model.core != nil {
            Color.clear.frame(height: laterHeight)
        }
    }

    /// Aurora of the period colours, still relative to the screen, under a dark scrim (texts and glass stay readable).
    @ViewBuilder private var backdrop: some View {
        ZStack {
            SFTheme.background(.dark)
            if effects.auroraVisible, let colors {
                AuroraView(colors: colors, speed: auroraSpeed(effects.intensity),
                           paused: !effects.auroraAnimated || !focused || scenePhase != .active)
                StatsLayout.scrim
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// An arrow exists when it leads somewhere from the requested period.
    private func canShift(_ delta: Int, _ firstPlay: Int64?) -> Bool {
        StatsTime.arrowTarget(requested, delta: delta, firstPlayMs: firstPlay, now: now) != nil
    }

    /// The arrows start from the requested period, not the shown one: while the new period arrives the page still shows
    /// the previous (Month chosen and back at once = the month before; two quick taps = two steps).
    private func shift(_ delta: Int) {
        guard let page = model.core?.core else { return }
        let at = Date()
        guard let next = StatsTime.arrowTarget(requested, delta: delta, firstPlayMs: page.firstPlay, now: at) else { return }
        past = StatsTime.isCurrent(next, now: at) ? nil : next
    }

    /// Shortly after local midnight (a day can last 23 or 25 hours: computed from the calendar).
    private func waitForMidnight() async {
        let end = StatsTime.dayRange(now).end
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let wait = max(1000, end - nowMs + 1000)
        try? await Task.sleep(for: .milliseconds(wait))
        guard !Task.isCancelled else { return }
        now = Date()
    }
}

/// Identity of a read task: it restarts when the key changes or the screen comes back in focus.
private struct StatsLoadID: Equatable {
    let key: String
    let focused: Bool
}

/// Native segmented picker, always dark (SF `PeriodPicker`).
private struct StatsPeriodPicker: View {
    @Binding var kind: StatsPeriodKind

    private static let kinds: [StatsPeriodKind] = [.week, .month, .year, .all]

    private static func label(_ kind: StatsPeriodKind) -> String {
        switch kind {
        case .week: SFText.t("stats.period.week")
        case .month: SFText.t("stats.period.month")
        case .year: SFText.t("stats.period.year")
        case .all: SFText.t("stats.period.all")
        }
    }

    var body: some View {
        Picker(SFText.t("stats.period.picker"), selection: $kind) {
            ForEach(Self.kinds, id: \.self) { k in
                Text(Self.label(k)).tag(k)
            }
        }
        .pickerStyle(.segmented)
        .frame(height: 34)
        .accessibilityLabel(SFText.t("stats.period.picker"))
    }
}

/// The wheel appears only if the read lasts: from the memo the page comes first and nothing flashes (300 ms, then a
/// 200 ms fade).
private struct StatsLoadingIndicator: View {
    @State private var shown = false

    var body: some View {
        ProgressView()
            .tint(StatsColors.secondary)
            .accessibilityLabel(SFText.t("stats.loading"))
            .opacity(shown ? 1 : 0)
            .frame(maxWidth: .infinity, minHeight: 160)
            .task {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                withAnimation(StatsMotion.inOutQuad(0.2)) { shown = true }
            }
    }
}

/// «Retry» of the error states (SF `RetryButton`): accent pill 28/12, radius 24, 16/600 white.
private struct StatsRetryButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(SFText.t("common.retry"))
                .font(.sf(16, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 28)
                .padding(.vertical, 12)
                .background(StatsColors.accent, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        .buttonStyle(PressOpacityStyle())
        .padding(.top, 12)
    }
}

/// Second part of the page (mood, discovery, labels, skipped, streak and milestones).
private struct StatsLaterSection: View {
    let insights: StatsInsights
    let board: [BoardMedal]?
    let ui: MusicUI

    var body: some View {
        VStack(spacing: 14) {
            StatsMoodCard(mood: insights.mood, moods: insights.moods)
            if let discovery = insights.discovery {
                StatsDiscoverySection(discovery: discovery, ui: ui)
            }
            if !insights.labels.isEmpty {
                StatsLabelsCard(labels: insights.labels, ui: ui)
            }
            if !insights.skipped.isEmpty {
                StatsSkippedCard(skipped: insights.skipped)
            }
            StatsStreakCard(streak: insights.streak, rings: insights.rings)
            if let board {
                StatsMilestonesCard(medals: board, open: { ui.open(.milestones) })
            }
        }
    }
}

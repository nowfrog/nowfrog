import SwiftUI
import UIKit
import NowfrogCore

enum GamePeriodText {
    /// "Dec 14 – 20, 2026", "December 2026", "2026", "All Time"
    static func title(_ p: GameStats.PlayPeriod, calendar: Calendar) -> String {
        switch p.kind {
        case .all: return "All Time"
        case .year: return p.start.formatted(.dateTime.year())
        case .month: return p.start.formatted(.dateTime.month(.wide).year())
        case .day: return day(p.start)
        case .week, .days:
            let last = p.lastDay(calendar)
            guard last > p.start else { return day(p.start) }
            return (p.start..<last).formatted(.interval.day().month(.abbreviated).year())
        }
    }

    static func day(_ d: Date) -> String {
        d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year())
    }

    static func month(_ m: Int) -> String {
        let names = Calendar.current.standaloneMonthSymbols
        return names.indices.contains(m - 1) ? names[m - 1] : "\(m)"
    }

    static func name(_ kind: GameStats.PeriodKind) -> String {
        switch kind {
        case .day, .days: return "Day"
        case .week: return "Week"
        case .month: return "Month"
        case .year: return "Year"
        case .all: return "All"
        }
    }

    /// The bars of a period: a day opens its sessions, a month or a year its own Play Time.
    static func bars(_ s: GameStats.PlaySummary, calendar: Calendar) -> [GameBar] {
        let every = max(1, (s.bars.count + 7) / 8)
        return s.bars.enumerated().map { i, bar in
            let start = bar.period.start
            let label: String
            switch s.period.kind {
            case .week: label = start.formatted(.dateTime.weekday(.abbreviated))
            case .year: label = start.formatted(.dateTime.month(.narrow))
            case .all: label = i % every == 0 ? start.formatted(.dateTime.year()) : ""
            default: label = i % 7 == 0 ? start.formatted(.dateTime.day()) : ""
            }
            let route: GameRoute = bar.period.kind == .day ? .sessions(game: nil, period: bar.period) : .playTime(bar.period)
            let spoken = "\(title(bar.period, calendar: calendar)), \(GameStats.durationText(bar.minutes))"
            return GameBar(id: i, value: bar.minutes, label: label, spoken: spoken, route: route)
        }
    }
}

/// Time played in a week, a month, a year or ever: chart, figures and every game, going back as far as the log does.
struct GamePlayTimeView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var period: GameStats.PlayPeriod
    @State private var log: GameStats.PlayLog?
    /// Worked out when the period or the log changes, not while drawing.
    @State private var summary: GameStats.PlaySummary?
    @State private var bars: [GameBar] = []
    @State private var now = Date()
    @State private var clock = 0

    init(period: GameStats.PlayPeriod) {
        _period = State(initialValue: period)
    }

    private struct LoadKey: Equatable {
        let activity: Int
        let clock: Int
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Picker("Period", selection: Binding(get: { period.kind }, set: { choose($0) })) {
                    ForEach(GameStats.PeriodKind.switchable, id: \.self) { Text(GamePeriodText.name($0)).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                stepper
                if let log, let summary {
                    overview(summary)
                    sessionsLinks(summary, total: log.sessions.count)
                    games(summary)
                }
            }
            .padding(.horizontal, MediaLayout.margin)
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Play Time")
        .navigationBarTitleDisplayMode(.inline)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in clock += 1 }
        .task(id: LoadKey(activity: env.games.activityRevision, clock: clock)) { await load() }
    }

    private func load() async {
        let events = await env.games.allActivity()
        let calendar = env.games.calendar
        log = await Task.detached(priority: .userInitiated) { GameStats.PlayLog(events, calendar: calendar) }.value
        show(period)
    }

    private func show(_ p: GameStats.PlayPeriod) {
        now = Date()
        period = p
        let new = log?.summary(p, now: now)
        summary = new
        bars = new.map { GamePeriodText.bars($0, calendar: env.games.calendar) } ?? []
    }

    private func choose(_ kind: GameStats.PeriodKind) {
        guard kind != period.kind else { return }
        show(log?.switched(period, to: kind, now: Date()) ?? .containing(Date(), kind, calendar: env.games.calendar))
    }

    private var stepper: some View {
        let unit = GamePeriodText.name(period.kind).lowercased()
        return HStack {
            step("Previous \(unit)", "chevron.left", log?.previous(period))
            Spacer()
            VStack(spacing: 2) {
                Text(GamePeriodText.title(period, calendar: env.games.calendar)).font(.headline).multilineTextAlignment(.center)
                if period.kind != .all, period.contains(now) {
                    Text("This \(unit)").font(.caption).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer()
            step("Next \(unit)", "chevron.right", log?.next(period, now: now))
        }
        .frame(minHeight: 44)
    }

    @ViewBuilder private func step(_ label: String, _ symbol: String, _ target: GameStats.PlayPeriod?) -> some View {
        if period.kind != .all {
            Button {
                if let target { show(target) }
            } label: {
                Image(systemName: symbol).font(.headline).frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .tint(GamesPalette.accent)
            .disabled(target == nil)
            .accessibilityLabel(label)
        }
    }

    private func overview(_ s: GameStats.PlaySummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if s.sessions == 0 {
                Text("Nothing played.").font(.subheadline).foregroundStyle(.secondary)
            } else {
                GameStatTiles(spacing: 8) {
                    GameStatLink(value: GameStats.durationText(s.minutes), title: "Total", compact: true, route: nil)
                    GameStatLink(value: "\(s.sessions)", title: s.sessions == 1 ? "Session" : "Sessions", compact: true,
                                 route: .sessions(game: nil, period: s.period))
                    GameStatLink(value: GameStats.durationText(s.averagePerPlayedDay), title: "Per day played", compact: true, route: nil)
                }
                GameBarChart(title: "Time played, \(GamePeriodText.title(s.period, calendar: env.games.calendar))", bars: bars,
                             color: GamesPalette.accent, unit: .time, height: 180)
            }
        }
        .card()
    }

    @ViewBuilder private func sessionsLinks(_ s: GameStats.PlaySummary, total: Int) -> some View {
        if total > 0 {
            VStack(spacing: 12) {
                if s.sessions > 0, s.period.kind != .all {
                    sessionsLink("Sessions, \(GamePeriodText.title(s.period, calendar: env.games.calendar))", s.sessions, s.period)
                    Divider()
                }
                sessionsLink("All Sessions", total, .all)
            }
            .card()
        }
    }

    private func sessionsLink(_ title: String, _ count: Int, _ period: GameStats.PlayPeriod) -> some View {
        NavigationLink(value: GameRoute.sessions(game: nil, period: period)) {
            HStack {
                Text(title)
                Spacer()
                Text("\(count)").monospacedDigit().foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(count)")
    }

    @ViewBuilder private func games(_ s: GameStats.PlaySummary) -> some View {
        if !s.games.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Games").font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Text("\(s.games.count)").font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                }
                LazyVStack(spacing: 12) {
                    ForEach(Array(s.games.enumerated()), id: \.element.id) { i, game in
                        GamePlayedRow(rank: i + 1, game: game, period: s.period)
                    }
                }
            }
            .card()
        }
    }
}

/// A game and its time in a period; opens its sessions there.
struct GamePlayedRow: View {
    var rank: Int?
    let game: GameStats.GameMinutes
    let period: GameStats.PlayPeriod

    var body: some View {
        NavigationLink(value: GameRoute.sessions(game: game.itemId, period: period)) {
            HStack(spacing: 10) {
                if let rank {
                    Text("\(rank)").monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 24, alignment: .leading)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(game.title).lineLimit(2)
                    Text(GameCountText.sessions(game.sessions)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(GameStats.durationText(game.minutes)).monospacedDigit().foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .font(.subheadline)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}

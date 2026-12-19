import SwiftUI
import Charts
import NowfrogCore

/// Stats: the collection (counts, ratings, platforms, genres, years) and play time from logged sessions.
struct GameStatsView: View {
    var pagePicker: Binding<GamesPage>?
    @Environment(AppEnvironment.self) private var env
    @State private var events: [ActivityEvent] = []
    @State private var year = Calendar.current.component(.year, from: Date())

    var body: some View {
        let cal = env.games.calendar
        let lib = GameStats.library(env.games.games, tags: env.games.tags, calendar: cal)
        let play = GameStats.play(events, now: Date(), calendar: cal)
        ScrollView {
            VStack(spacing: 14) {
                PageSearchField()
                if let pagePicker {
                    SectionPagePicker(title: "Page", selection: pagePicker)
                }
                overview(lib)
                playCard(play)
                yearsCard(lib)
                monthsCard
                ratingsCard(lib)
                countsCard("Platforms", lib.platforms)
                countsCard("Genres", Array(lib.genres.prefix(10)))
            }
            .padding(.horizontal, MediaLayout.margin)
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
        .task(id: [env.games.games.count, env.games.activityRevision]) { events = await env.games.allActivity() }
    }

    private func overview(_ lib: GameStats.Library) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            GameStatTile(value: "\(lib.counts.total)", title: "Games")
            GameStatTile(value: "\(Int((lib.completionRate * 100).rounded()))%", title: "Completed")
            GameStatTile(value: lib.averageRating.map { GameFormat.ratingText(($0 * 10).rounded() / 10) } ?? "–", title: "Avg rating")
            GameStatTile(value: "\(lib.backlogHours) h", title: "Backlog")
            GameStatTile(value: "\(lib.favorites)", title: "Favourites")
            GameStatTile(value: "\(lib.withSaves)", title: "With saves")
        }
    }

    private func playCard(_ play: GameStats.Play) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Play Time").font(.headline)
            if play.sessions == 0 {
                Text("Log sessions from a game's page to see how much you play.")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 8) {
                    GameStatTile(value: GameStats.durationText(play.todayMinutes), title: "Today", compact: true)
                    GameStatTile(value: GameStats.durationText(play.weekMinutes), title: "7 days", compact: true)
                    GameStatTile(value: GameStats.durationText(play.monthMinutes), title: "30 days", compact: true)
                    GameStatTile(value: GameStats.durationText(play.yearMinutes), title: "Year", compact: true)
                }
                let days = play.lastDays(14, now: Date(), calendar: env.games.calendar)
                Chart(days) { d in
                    BarMark(x: .value("Day", d.day, unit: .day), y: .value("Minutes", d.minutes))
                        .foregroundStyle(GamesPalette.accent.gradient)
                        .cornerRadius(3)
                }
                .chartYAxis { AxisMarks(position: .leading) }
                .frame(height: 140)
                HStack {
                    Label("\(play.currentStreak) day streak", systemImage: "flame")
                    Spacer()
                    Text("Best \(play.longestStreak)").foregroundStyle(.secondary)
                }
                .font(.subheadline)
                ForEach(play.perGame.prefix(5)) { g in
                    HStack {
                        Text(g.title).lineLimit(1)
                        Spacer()
                        Text(GameStats.durationText(g.minutes)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .font(.subheadline)
                }
            }
        }
        .card()
    }

    @ViewBuilder private func yearsCard(_ lib: GameStats.Library) -> some View {
        if !lib.completedPerYear.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Completed per Year").font(.headline)
                Chart(lib.completedPerYear) { y in
                    BarMark(x: .value("Year", String(y.year)), y: .value("Games", y.count))
                        .foregroundStyle(GamesPalette.status(.completed).gradient)
                        .cornerRadius(3)
                }
                .frame(height: 160)
            }
            .card()
        }
    }

    @ViewBuilder private var monthsCard: some View {
        let months = GameStats.completedPerMonth(env.games.games, tags: env.games.tags, year: year)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Completed in \(String(year))").font(.headline)
                Spacer()
                Button { year -= 1 } label: { Image(systemName: "chevron.left") }
                    .accessibilityLabel("Previous year")
                Button { year += 1 } label: { Image(systemName: "chevron.right") }
                    .accessibilityLabel("Next year")
                    .disabled(year >= Calendar.current.component(.year, from: Date()))
            }
            let symbols = Calendar.current.veryShortMonthSymbols
            Chart(Array(months.enumerated()), id: \.offset) { m in
                BarMark(x: .value("Month", "\(m.offset + 1)"), y: .value("Games", m.element))
                    .foregroundStyle(GamesPalette.status(.completed).gradient)
                    .cornerRadius(3)
            }
            .chartXAxis {
                AxisMarks { v in
                    AxisValueLabel {
                        if let s = v.as(String.self), let i = Int(s), symbols.indices.contains(i - 1) { Text(symbols[i - 1]) }
                    }
                }
            }
            .frame(height: 140)
            Text("\(months.reduce(0, +)) games").font(.caption).foregroundStyle(.secondary)
        }
        .card()
    }

    @ViewBuilder private func ratingsCard(_ lib: GameStats.Library) -> some View {
        if lib.ratedCount > 0 {
            VStack(alignment: .leading, spacing: 10) {
                Text("Ratings").font(.headline)
                Chart(Array(lib.ratingBuckets.enumerated()), id: \.offset) { b in
                    BarMark(x: .value("Stars", "\(b.offset)"), y: .value("Games", b.element))
                        .foregroundStyle(GamesPalette.star.gradient)
                        .cornerRadius(3)
                }
                .frame(height: 140)
                Text("\(lib.ratedCount) rated games, by whole stars").font(.caption).foregroundStyle(.secondary)
            }
            .card()
        }
    }

    @ViewBuilder private func countsCard(_ title: String, _ list: [GameStats.Count]) -> some View {
        if !list.isEmpty {
            let top = list.map(\.count).max() ?? 1
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                ForEach(list) { c in
                    HStack(spacing: 10) {
                        Text(c.name).font(.subheadline).frame(width: 110, alignment: .leading).lineLimit(1)
                        GeometryReader { geo in
                            Capsule().fill(GamesPalette.accent.opacity(0.8))
                                .frame(width: max(4, geo.size.width * CGFloat(c.count) / CGFloat(max(top, 1))))
                        }
                        .frame(height: 10)
                        Text("\(c.count)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                            .frame(width: 34, alignment: .trailing)
                    }
                }
            }
            .card()
        }
    }
}

struct GameStatTile: View {
    let value: String
    let title: String
    var compact = false

    var body: some View {
        VStack(spacing: 2) {
            Text(value)
                .font(compact ? .subheadline.weight(.bold) : .title3.weight(.bold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(title).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

import SwiftUI
import UIKit
import NowfrogCore

/// Stats: the collection (counts, ratings, platforms, genres, years) and play time from logged sessions. Every number
/// opens the games or the sessions it counts.
struct GameStatsView: View {
    var pagePicker: Binding<GamesPage>?
    @Environment(AppEnvironment.self) private var env
    @State private var figures: GameStatsFigures?
    @State private var year = Calendar.current.component(.year, from: Date())
    @State private var clock = 0

    private struct LoadKey: Equatable {
        let library: Int
        let activity: Int
        let clock: Int
    }

    private static let genreRows = 10
    private static let gameRows = 5

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                PageSearchField()
                if let pagePicker {
                    SectionPagePicker(title: "Page", selection: pagePicker)
                }
                if let figures {
                    cards(figures)
                }
            }
            .padding(.horizontal, MediaLayout.margin)
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
        // Midnight or a new time zone: "today" and "this week" move.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in clock += 1 }
        .task(id: LoadKey(library: env.games.libraryRevision, activity: env.games.activityRevision, clock: clock)) { await load() }
    }

    private func load() async {
        let games = env.games.games, tags = env.games.tags, calendar = env.games.calendar
        let events = await env.games.allActivity()
        let new = await Task.detached(priority: .userInitiated) {
            GameStatsFigures(games: games, tags: tags, events: events, now: Date(), calendar: calendar)
        }.value
        // A later change is already being worked out.
        if !Task.isCancelled { figures = new }
    }

    @ViewBuilder private func cards(_ f: GameStatsFigures) -> some View {
        overview(f.library)
        playCard(f)
        statusCard(f.library.counts)
        yearsCard(f.library)
        monthsCard(f)
        ratingsCard(f.library)
        platformsCard(f.library)
        genresCard(f.library)
    }

    private func overview(_ lib: GameStats.Library) -> some View {
        GameStatTiles {
            tile("\(lib.counts.total)", "Games", lib.counts.total, .all)
            tile("\(Int((lib.completionRate * 100).rounded()))%", "Completed", lib.counts.completed, .status(.completed))
            tile(lib.averageRating.map { GameFormat.ratingText(($0 * 10).rounded() / 10) } ?? "–", "Avg rating", lib.ratedCount, .rated)
            tile("\(lib.backlogHours) h", "Backlog", lib.backlogHours, .backlogHours)
            tile("\(lib.favorites)", "Favourites", lib.favorites, .favorites)
            tile("\(lib.withSaves)", "With saves", lib.withSaves, .withSaves)
        }
    }

    private func tile(_ value: String, _ title: String, _ count: Int, _ selection: GameStats.Selection) -> some View {
        GameStatLink(value: value, title: title, route: count > 0 ? GameRoute.stat(selection) : nil)
    }

    // MARK: Play time

    private func playCard(_ f: GameStatsFigures) -> some View {
        let play = f.play
        return VStack(alignment: .leading, spacing: 12) {
            GameStatsHeader(title: "Play Time", seeAll: play.sessions == 0 ? nil : GameRoute.playTime(f.week))
            if play.sessions == 0 {
                Text("Log sessions from a game's page to see how much you play.")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                playTiles(f)
                Text("Last 14 days").font(.caption).foregroundStyle(.secondary)
                GameBarChart(title: "Time played, last 14 days", bars: f.days, color: GamesPalette.accent, unit: .time)
                streaks(play)
                ForEach(play.perGame.prefix(Self.gameRows)) { GamePlayedRow(game: $0, period: .all) }
                if play.perGame.count > Self.gameRows {
                    GameStatNote(text: "All \(play.perGame.count) games played", route: .playTime(.all))
                }
            }
        }
        .card()
    }

    private func playTiles(_ f: GameStatsFigures) -> some View {
        let play = f.play
        return GameStatTiles(spacing: 8) {
            playTile(play.todayMinutes, "Today", play.todayMinutes > 0 ? .sessions(game: nil, period: f.today) : .playTime(f.week))
            playTile(play.weekMinutes, "This week", .playTime(f.week))
            playTile(play.monthMinutes, "This month", .playTime(f.month))
            playTile(play.yearMinutes, "This year", .playTime(f.year))
            playTile(play.totalMinutes, "All time", .playTime(.all))
            GameStatLink(value: "\(play.sessions)", title: play.sessions == 1 ? "Session" : "Sessions", compact: true,
                         route: .sessions(game: nil, period: .all))
        }
    }

    private func playTile(_ minutes: Int, _ title: String, _ route: GameRoute) -> some View {
        GameStatLink(value: GameStats.durationText(minutes), title: title, compact: true, route: route)
    }

    private func streaks(_ play: GameStats.Play) -> some View {
        HStack {
            streak(Label("\(play.currentStreak) day streak", systemImage: "flame"), play.currentStreakPeriod)
            Spacer()
            streak(Text("Best \(play.longestStreak)").foregroundStyle(.secondary), play.longestStreakPeriod)
        }
        .font(.subheadline)
    }

    /// Opens the sessions of the streak's days.
    @ViewBuilder private func streak<L: View>(_ label: L, _ days: GameStats.PlayPeriod?) -> some View {
        if let days {
            NavigationLink(value: GameRoute.sessions(game: nil, period: days)) {
                label.padding(.vertical, 4).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            label
        }
    }

    // MARK: The collection

    private func statusCard(_ counts: GameCounts) -> some View {
        let top = max(counts.playing, counts.completed, counts.backlog)
        return VStack(alignment: .leading, spacing: 4) {
            GameStatsHeader(title: "Status")
            statusRow(.playing, counts.playing, top)
            statusRow(.completed, counts.completed, top)
            statusRow(.backlog, counts.backlog, top)
        }
        .card()
    }

    private func statusRow(_ status: GameStatus, _ count: Int, _ top: Int) -> some View {
        GameCountRow(name: status.label, count: count, top: top, color: GamesPalette.status(status), selection: .status(status))
    }

    @ViewBuilder private func yearsCard(_ lib: GameStats.Library) -> some View {
        if !lib.completedPerYear.isEmpty || lib.completedUndated > 0 {
            VStack(alignment: .leading, spacing: 10) {
                GameStatsHeader(title: "Completed per Year")
                if !lib.completedPerYear.isEmpty {
                    GameBarChart(title: "Completed per year", bars: yearBars(lib.completedPerYear),
                                 color: GamesPalette.status(.completed), height: 160)
                }
                if lib.completedUndated > 0 {
                    GameStatNote(text: "\(GameCountText.games(lib.completedUndated)) completed without a date", route: .stat(.completedUndated))
                }
            }
            .card()
        }
    }

    private func yearBars(_ years: [GameStats.YearCount]) -> [GameBar] {
        let every = max(1, (years.count + 7) / 8)
        return years.enumerated().map { i, y in
            GameBar(id: i, value: y.count, label: i % every == 0 ? String(y.year) : "",
                    spoken: "\(y.year), \(GameCountText.games(y.count))", route: .stat(.completedYear(y.year)))
        }
    }

    @ViewBuilder private func monthsCard(_ f: GameStatsFigures) -> some View {
        let years = f.library.completedPerYear
        if let first = years.first?.year, let last = years.last?.year {
            let months = f.months[year] ?? Array(repeating: 0, count: 12)
            let total = years.first { $0.year == year }?.count ?? 0
            let undated = total - months.reduce(0, +)
            let thisYear = Calendar.current.component(.year, from: Date())
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Completed in \(String(year))").font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button { year -= 1 } label: { Image(systemName: "chevron.left") }
                        .accessibilityLabel("Previous year")
                        .disabled(year <= first)
                    Button { year += 1 } label: { Image(systemName: "chevron.right") }
                        .accessibilityLabel("Next year")
                        .disabled(year >= max(last, thisYear))
                }
                GameBarChart(title: "Completed by month, \(String(year))", bars: monthBars(months), color: GamesPalette.status(.completed))
                GameStatNote(text: GameCountText.games(total) + (undated > 0 ? ", \(undated) without a month" : ""),
                             route: total > 0 ? GameRoute.stat(.completedYear(year)) : nil)
            }
            .card()
        }
    }

    private func monthBars(_ months: [Int]) -> [GameBar] {
        let symbols = Calendar.current.veryShortMonthSymbols
        return months.enumerated().map { i, n in
            GameBar(id: i, value: n, label: symbols.indices.contains(i) ? symbols[i] : String(i + 1),
                    spoken: "\(GamePeriodText.month(i + 1)) \(year), \(GameCountText.games(n))",
                    route: .stat(.completedMonth(year: year, month: i + 1)))
        }
    }

    @ViewBuilder private func ratingsCard(_ lib: GameStats.Library) -> some View {
        if lib.ratedCount > 0 {
            let unrated = lib.counts.total - lib.ratedCount
            VStack(alignment: .leading, spacing: 10) {
                GameStatsHeader(title: "Ratings")
                GameBarChart(title: "Ratings, by whole stars", bars: ratingBars(lib.ratingBuckets), color: GamesPalette.star)
                GameStatNote(text: "\(GameCountText.games(lib.ratedCount)) rated, by whole stars", route: .stat(.rated))
                if unrated > 0 {
                    GameStatNote(text: "\(GameCountText.games(unrated)) not rated", route: .stat(.unrated))
                }
            }
            .card()
        }
    }

    /// Ratings 1…10 (the first bucket is unused).
    private func ratingBars(_ buckets: [Int]) -> [GameBar] {
        buckets.dropFirst().enumerated().map { i, n in
            GameBar(id: i, value: n, label: String(i + 1), spoken: "Rating \(i + 1), \(GameCountText.games(n))", route: .stat(.rating(i + 1)))
        }
    }

    @ViewBuilder private func platformsCard(_ lib: GameStats.Library) -> some View {
        if !lib.platforms.isEmpty {
            let top = max(lib.platforms.first?.count ?? 0, lib.noPlatform)
            VStack(alignment: .leading, spacing: 4) {
                GameStatsHeader(title: "Platforms")
                ForEach(lib.platforms) { GameCountRow(name: $0.name, count: $0.count, top: top, selection: .platform($0.name)) }
                if lib.noPlatform > 0 {
                    GameCountRow(name: "No platform", count: lib.noPlatform, top: top, color: .secondary, selection: .noPlatform)
                }
            }
            .card()
        }
    }

    @ViewBuilder private func genresCard(_ lib: GameStats.Library) -> some View {
        if !lib.genres.isEmpty {
            let shown = Array(lib.genres.prefix(Self.genreRows))
            let more = lib.genres.count > shown.count || lib.noGenre > 0
            let top = shown.first?.count ?? 1
            VStack(alignment: .leading, spacing: 4) {
                GameStatsHeader(title: "Genres", seeAll: more ? GameRoute.genres : nil)
                ForEach(shown) { GameCountRow(name: $0.name, count: $0.count, top: top, selection: .genre($0.name)) }
            }
            .card()
        }
    }
}

/// Everything the Stats page shows, worked out once per change of the library, the sessions or the day.
struct GameStatsFigures: Sendable {
    let library: GameStats.Library
    /// Completed per month, for every year with completions.
    let months: [Int: [Int]]
    let play: GameStats.Play
    let days: [GameBar]
    let today: GameStats.PlayPeriod
    let week: GameStats.PlayPeriod
    let month: GameStats.PlayPeriod
    let year: GameStats.PlayPeriod

    init(games: [GameRecord], tags: [GameTag], events: [ActivityEvent], now: Date, calendar: Calendar) {
        let library = GameStats.library(games, tags: tags, calendar: calendar)
        let play = GameStats.play(events, now: now, calendar: calendar)
        var months: [Int: [Int]] = [:]
        for y in library.completedPerYear { months[y.year] = GameStats.completedPerMonth(games, tags: tags, year: y.year) }
        self.library = library
        self.play = play
        self.months = months
        days = play.lastDays(14, now: now, calendar: calendar).enumerated().map { i, d in
            GameBar(id: i, value: d.minutes, label: d.day.formatted(.dateTime.day()),
                    spoken: "\(GamePeriodText.day(d.day)), \(GameStats.durationText(d.minutes))",
                    route: .sessions(game: nil, period: .containing(d.day, .day, calendar: calendar)))
        }
        today = .containing(now, .day, calendar: calendar)
        week = .containing(now, .week, calendar: calendar)
        month = .containing(now, .month, calendar: calendar)
        year = .containing(now, .year, calendar: calendar)
    }
}

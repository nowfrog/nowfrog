import SwiftUI
import Charts
import NowfrogCore

/// `stats.html`: All Watched or one list — hero, info cards, facts, people, charts, top and lowest rated.
struct MovieStatsView: View {
    let initial: String?
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var selection = MovieStatsView.allWatched
    @State private var route: MovieRoute?

    static let allWatched = "__all_watched"

    private var catalog: MovieCatalog { env.movies.catalog }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                MoviesListPicker(catalog: catalog, selected: selection, allWatchedSlug: Self.allWatched) { selection = $0 }
                    .padding(.horizontal, -16)
                if selection == Self.allWatched {
                    watchedPage
                } else if let list = catalog.list(selection) {
                    listPage(list)
                }
            }
            .padding(16)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Movie Stats")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
        .navigationDestination(item: $route) { MovieDetailView(route: $0) }
        .onAppear {
            if let initial, catalog.list(initial) != nil { selection = initial }
        }
    }

    private func open(_ m: Movie) {
        route = MovieRoute(id: m.id, list: catalog.lists(containing: m.id).first ?? selection)
    }

    // MARK: One list

    @ViewBuilder
    private func listPage(_ list: MovieList) -> some View {
        let movies = catalog.movies(in: list.slug)
        if movies.isEmpty {
            ContentUnavailableView("Empty list.", systemImage: "film").padding(.top, 40)
        } else {
            let s = MovieStats.analyze(movies)
            let color = Color(movieHex: list.color)
            MovieStatsHero(count: s.count, label: MovieStats.heroLabel(slug: list.slug),
                           text: MovieStats.heroText(slug: list.slug, summary: s), colors: [color, color.opacity(0.55)])
            infoGrid([
                MovieStatsInfo(value: s.averageText, label: "Avg Rating"),
                MovieStatsInfo(value: s.genres.first?.name ?? "—", label: "Top Genre", foot: s.genres.first.map { "\($0.count) films" }),
                MovieStatsInfo(value: s.countries.first?.name ?? "—", label: "Top Country", foot: s.countries.first.map { "\($0.count) films" }),
            ], minutes: s.totalMinutes)
            MovieStatsFacts(facts: MovieStats.facts(slug: list.slug, summary: s))
            people(MovieStats.directorsTitle(slug: list.slug), s.topDirectors)
            people(MovieStats.actorsTitle(slug: list.slug), s.topActors)
            MovieStatsSection(title: "Charts") {
                MovieStatsCharts(summary: s, color: color, genreLimit: 8, countryLimit: 8)
            }
            posters(MovieStats.topTitle(slug: list.slug), s.topRated, showDate: false)
            if MovieStats.showsLowest(slug: list.slug, summary: s) {
                posters("Lowest Rated", s.lowestRated, showDate: false)
            }
        }
    }

    // MARK: All Watched

    @ViewBuilder
    private var watchedPage: some View {
        let unique = catalog.allWatched()
        if unique.isEmpty {
            ContentUnavailableView("No watched movies.", systemImage: "eye.slash").padding(.top, 40)
        } else {
            let s = MovieStats.analyze(unique)
            let w = MovieStats.watched(unique: unique, events: catalog.watchEvents())
            let accent = Color(hex: 0xff9500)
            MovieStatsHero(count: s.count, label: "movies watched. Ever.",
                           text: "\(s.count) movies, \(w.perYear.count) years. Here's your journey.",
                           colors: [accent, Color(hex: 0xff6482)])
            infoGrid([
                MovieStatsInfo(value: s.averageText, label: "Avg Rating", foot: s.average >= 7 ? "High standards." : "Eclectic taste."),
                MovieStatsInfo(value: w.bestYear?.name ?? "—", label: "Best Year", foot: "\(w.bestYear?.count ?? 0) movies"),
                MovieStatsInfo(value: s.genres.first?.name ?? "—", label: "Fav Genre", foot: s.genres.first.map { "\($0.count) films" }),
            ], minutes: s.totalMinutes)
            MovieStatsFacts(facts: w.facts)
            MovieStatsSection(title: "Movies Per Year") {
                Chart(w.perYear) { t in
                    BarMark(x: .value("Year", t.name), y: .value("Movies", t.count))
                        .foregroundStyle(Color(movieHex: MovieStats.yearColor(t.name)))
                        .cornerRadius(8)
                }
                .frame(height: 200)
            }
            MovieStatsSection(title: "Your Journey") {
                MovieJourneyCharts(summary: w, accent: accent)
            }
            people("Most Watched Directors", s.topDirectors)
            people("Most Watched Actors", s.topActors)
            MovieStatsSection(title: "Ratings & Genres") {
                MovieStatsCharts(summary: s, color: accent, genreLimit: 10, countryLimit: 10)
            }
            posters("Top Rated — All Time", s.topRated, showDate: false)
            posters("Recently Watched", w.recent, showDate: true)
        }
    }

    // MARK: Pieces

    private func infoGrid(_ cards: [MovieStatsInfo], minutes: Int) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            MovieStatsInfoCard(info: cards[0])
            MovieRuntimeCard(minutes: minutes)
            ForEach(cards.dropFirst(), id: \.label) { MovieStatsInfoCard(info: $0) }
        }
    }

    @ViewBuilder
    private func people(_ title: String, _ people: [PersonTally]) -> some View {
        if !people.isEmpty {
            MovieStatsSection(title: title) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 8)], spacing: 12) {
                    ForEach(people) { p in
                        MoviePersonCell(name: p.person.name, detail: "\(p.count) films", profilePath: p.person.profilePath)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func posters(_ title: String, _ movies: [Movie], showDate: Bool) -> some View {
        if !movies.isEmpty {
            MovieStatsSection(title: title) {
                MediaGrid(.adaptive(minimum: 96), spacing: 10, rowSpacing: 12) {
                    ForEach(movies) { m in
                        Button { open(m) } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                MoviePoster(path: m.posterPath, size: .w342, corner: 8)
                                if showDate, let d = m.addedDate {
                                    Text(MovieDates.display(d)).font(.caption2).foregroundStyle(.secondary)
                                } else if let r = MovieRating.value(m.rating) {
                                    Text(MovieRating.text(r)).font(.caption.weight(.heavy)).foregroundStyle(Color(hex: 0x34c759))
                                }
                                Text(m.title).font(.caption2.weight(.semibold)).lineLimit(2, reservesSpace: true)
                                    .foregroundStyle(.primary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

struct MovieStatsInfo {
    var value: String
    var label: String
    var foot: String? = nil
}

struct MovieStatsInfoCard: View {
    let info: MovieStatsInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(info.value).font(.title2.weight(.bold)).lineLimit(1).minimumScaleFactor(0.6)
            Text(info.label).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            if let foot = info.foot { Text(foot).font(.caption2).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, minHeight: 74, alignment: .leading)
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 18, style: .continuous))
    }
}

/// "Runtime (hours)" — tap to switch to days, months, years.
struct MovieRuntimeCard: View {
    let minutes: Int
    @State private var index = 0

    var body: some View {
        let units = MovieStats.runtimeUnits(totalMinutes: minutes)
        let unit = units[index % units.count]
        Button {
            withAnimation(.snappy) { index += 1 }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(unit.value).font(.title2.weight(.bold)).lineLimit(1).minimumScaleFactor(0.6)
                    .contentTransition(.numericText())
                Text("Runtime (\(unit.label))").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text("tap to switch").font(.caption2).foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, minHeight: 74, alignment: .leading)
            .padding(14)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

/// The gradient hero with the count rolling up.
struct MovieStatsHero: View {
    let count: Int
    let label: String
    let text: String
    let colors: [Color]
    @State private var shown = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(shown.formatted())
                .font(.system(size: 56, weight: .heavy, design: .rounded))
                .contentTransition(.numericText(value: Double(shown)))
            Text(label).font(.headline)
            Text(text).font(.subheadline).opacity(0.9)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(22)
        .background(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: .rect(cornerRadius: 26, style: .continuous))
        .task(id: count) {
            shown = 0
            withAnimation(.easeOut(duration: 0.9)) { shown = count }
        }
    }
}

struct MovieStatsFacts: View {
    let facts: [String]

    var body: some View {
        if !facts.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(facts, id: \.self) { f in
                    Text(moviesMarkdown(f)).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .card()
        }
    }
}

struct MovieStatsSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title3.weight(.bold))
            content
        }
    }
}

/// Rating distribution, genres (doughnut), decades and countries.
struct MovieStatsCharts: View {
    let summary: MovieStatsSummary
    let color: Color
    let genreLimit: Int
    let countryLimit: Int

    var body: some View {
        VStack(spacing: 12) {
            chartCard("Rating Distribution") {
                Chart(summary.ratingBuckets) { t in
                    BarMark(x: .value("Rating", t.name), y: .value("Films", t.count))
                        .foregroundStyle(color.opacity(0.8))
                        .cornerRadius(6)
                }
            }
            chartCard("Genres") { genres }
            if !summary.decades.isEmpty {
                chartCard("By Decade") {
                    Chart(summary.decades) { t in
                        BarMark(x: .value("Decade", t.name), y: .value("Films", t.count))
                            .foregroundStyle(color.opacity(0.55))
                            .cornerRadius(6)
                    }
                }
            }
            if !summary.countries.isEmpty {
                chartCard("Countries") {
                    Chart(Array(summary.countries.prefix(countryLimit))) { t in
                        BarMark(x: .value("Films", t.count), y: .value("Country", t.name))
                            .foregroundStyle(color.opacity(0.7))
                            .cornerRadius(6)
                    }
                }
            }
        }
    }

    private var genres: some View {
        let top = Array(summary.genres.prefix(genreLimit))
        let palette = MovieStats.palette
        return Chart(Array(top.enumerated()), id: \.element.name) { item in
            SectorMark(angle: .value("Films", item.element.count), innerRadius: .ratio(0.55), angularInset: 1.5)
                .foregroundStyle(by: .value("Genre", item.element.name))
        }
        .chartForegroundStyleScale(domain: top.map(\.name), range: top.indices.map { Color(movieHex: palette[$0 % palette.count]) })
        .chartLegend(position: .trailing, alignment: .center)
    }

    private func chartCard<C: View>(_ title: String, @ViewBuilder _ chart: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold))
            chart().frame(height: 190)
        }
        .card()
    }
}

/// All Watched: cumulative total and monthly activity.
struct MovieJourneyCharts: View {
    let summary: WatchedSummary
    let accent: Color

    var body: some View {
        VStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Cumulative Total").font(.subheadline.weight(.semibold))
                Chart(summary.cumulative) { t in
                    AreaMark(x: .value("Month", t.name), y: .value("Total", t.count))
                        .foregroundStyle(accent.opacity(0.15))
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("Month", t.name), y: .value("Total", t.count))
                        .foregroundStyle(accent)
                        .interpolationMethod(.monotone)
                }
                .chartXAxis { AxisMarks(values: .automatic(desiredCount: 6)) }
                .frame(height: 190)
            }
            .card()
            VStack(alignment: .leading, spacing: 8) {
                Text("Monthly Activity").font(.subheadline.weight(.semibold))
                Chart(summary.perMonth) { t in
                    BarMark(x: .value("Month", t.name), y: .value("Movies", t.count))
                        .foregroundStyle(accent.opacity(0.55))
                        .cornerRadius(3)
                }
                .chartXAxis { AxisMarks(values: .automatic(desiredCount: 6)) }
                .frame(height: 190)
            }
            .card()
        }
    }
}

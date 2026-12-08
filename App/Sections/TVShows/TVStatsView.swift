import SwiftUI
import Charts
import NowfrogCore

/// TVfrog's stats page (stats.html) plus what real watch dates add: streaks, months, hours.
struct TVStatsView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var stats: TVStats?

    var body: some View {
        let model = env.tvShows
        ScrollView {
            if let stats {
                VStack(alignment: .leading, spacing: 14) {
                    totals(stats)
                    dated(stats)
                    if !stats.mostWatched.isEmpty { mostWatched(stats) }
                    if !stats.completion.isEmpty { completion(stats) }
                    bars("Episodes by Genre", stats.episodesByGenre, color: Color(hex: 0x3d7bff))
                    bars("Episodes by Network", stats.episodesByNetwork, color: Color(hex: 0x5856d6))
                    seen(stats)
                    bars("Seen · Genres", stats.genres, color: Color(hex: 0x007aff))
                    bars("Seen · Networks", stats.networks, color: Color(hex: 0xaf52de))
                    bars("Seen · Decades", stats.decades, color: Color(hex: 0xff9500), sortByLabel: true)
                    bars("Seen · Countries", stats.countries, color: Color(hex: 0x34c759))
                    bars("Seen · Status", stats.statuses, color: Color(hex: 0xff3b30))
                    bars("Seen · Added per Year", stats.addedPerYear, color: Color(hex: 0x30b0c7), sortByLabel: true)
                    if !stats.topActors.isEmpty { actors(stats) }
                    showList("Top Rated", stats.topRated) { $0.rating.map { "★ " + String(format: "%.1f", $0) } ?? "" }
                    showList("Longest", stats.longest) { s in s.episodeCount.map { "\($0) episodes" } ?? "" }
                    showList("Recently Added", stats.recentlyAdded) { $0.addedDate ?? "" }
                    if !stats.funFacts.isEmpty { funFacts(stats) }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 30)
            } else {
                ProgressView().padding(.top, 80)
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Stats")
        .task(id: model.doc) {
            let doc = model.doc
            let now = Date()
            let calendar = model.calendar
            stats = await Task.detached(priority: .userInitiated) { TVStats.compute(doc, now: now, calendar: calendar) }.value
        }
    }

    private func tile(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title2.bold()).monospacedDigit()
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func totals(_ s: TVStats) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Watched").font(.headline)
            HStack {
                tile("\(s.episodesWatched)", "episodes")
                tile("\(s.showsWatched)", "shows")
                tile("\(s.hoursWatched)", "hours")
            }
            HStack {
                tile(String(format: "%.1f", s.daysWatched), "days of TV")
                tile("\(s.seenCount)", "in Seen")
                tile(s.averageRating.map { String(format: "%.1f", $0) } ?? "–", "avg rating")
            }
        }
        .card()
    }

    @ViewBuilder
    private func dated(_ s: TVStats) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Since \(s.firstDated?.formatted(date: .abbreviated, time: .omitted) ?? "nowfrog")").font(.headline)
            if s.datedEpisodes == 0 {
                Text("Episodes you tick from now on keep their date and time: streaks, months and hours appear here. Older ticks have no real date.")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                HStack {
                    tile("\(s.thisWeek)", "this week")
                    tile("\(s.thisMonth)", "this month")
                    tile("\(s.thisYear)", "this year")
                }
                HStack {
                    tile("\(s.currentStreak)", "day streak")
                    tile("\(s.bestStreak)", "best streak")
                    tile("\(s.datedEpisodes)", "with a date")
                }
                if s.perMonth.contains(where: { $0.count > 0 }) {
                    Chart(s.perMonth) { m in
                        BarMark(x: .value("Month", String(m.label.suffix(2))), y: .value("Episodes", m.count))
                            .foregroundStyle(Color(hex: 0x3d7bff))
                    }
                    .frame(height: 140)
                }
                hours(s)
                if !s.lastWatched.isEmpty {
                    Text("Last Watched").font(.subheadline.weight(.semibold)).padding(.top, 4)
                    ForEach(s.lastWatched.prefix(8)) { r in
                        HStack {
                            Text(r.show.name).lineLimit(1)
                            Text(r.episode.code).foregroundStyle(.secondary)
                            Spacer()
                            Text(r.at.formatted(.relative(presentation: .named))).font(.caption).foregroundStyle(.secondary)
                        }
                        .font(.subheadline)
                    }
                }
            }
        }
        .card()
    }

    private func hours(_ s: TVStats) -> some View {
        let points = s.byHour.enumerated().map { HourPoint(hour: $0.offset, count: $0.element) }
        return Chart(points) { p in
            BarMark(x: .value("Hour", p.hour), y: .value("Episodes", p.count))
                .foregroundStyle(Color(hex: 0x5856d6))
        }
        .chartXScale(domain: 0...23)
        .chartXAxis { AxisMarks(values: [0, 6, 12, 18, 23]) }
        .frame(height: 110)
    }

    private struct HourPoint: Identifiable {
        let hour: Int
        let count: Int
        var id: Int { hour }
    }

    private func mostWatched(_ s: TVStats) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Most Watched").font(.headline)
            ForEach(s.mostWatched.prefix(10)) { item in
                HStack {
                    TVPoster(url: item.show.image?.best, name: item.show.name, width: 30)
                    Text(item.show.name).lineLimit(1)
                    Spacer()
                    Text("\(item.count) eps").foregroundStyle(.secondary).monospacedDigit()
                }
                .font(.subheadline)
            }
        }
        .card()
    }

    private func completion(_ s: TVStats) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Completion").font(.headline)
            ForEach(s.completion.prefix(15)) { c in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(c.show.name).lineLimit(1)
                        Spacer()
                        Text("\(c.watched)/\(c.total)").foregroundStyle(.secondary).monospacedDigit()
                    }
                    .font(.subheadline)
                    ProgressView(value: c.fraction).tint(c.fraction >= 1 ? Color(hex: 0x34c759) : Color(hex: 0x3d7bff))
                }
            }
        }
        .card()
    }

    private func seen(_ s: TVStats) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Seen List").font(.headline)
            HStack {
                tile("\(s.seenCount)", "shows")
                tile("\(s.totalSeasons)", "seasons")
                tile("\(s.totalSeenEpisodes)", "episodes")
            }
            HStack {
                tile("\(s.averageEpisodes)", "avg episodes")
                tile(s.averageRating.map { String(format: "%.1f", $0) } ?? "–", "avg rating")
                Spacer().frame(maxWidth: .infinity)
            }
        }
        .card()
    }

    @ViewBuilder
    private func bars(_ title: String, _ items: [TVStats.Count], color: Color, sortByLabel: Bool = false) -> some View {
        if !items.isEmpty {
            let shown = sortByLabel ? items.sorted { $0.label < $1.label } : Array(items.prefix(10))
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                Chart(shown) { item in
                    BarMark(x: .value("Count", item.count), y: .value("Name", item.label))
                        .foregroundStyle(color)
                        .annotation(position: .trailing) {
                            Text("\(item.count)").font(.caption2).foregroundStyle(.secondary)
                        }
                }
                .chartXAxis(.hidden)
                .frame(height: CGFloat(shown.count) * 26 + 10)
            }
            .card()
        }
    }

    private func actors(_ s: TVStats) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Top Actors").font(.headline)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(s.topActors.prefix(20)) { p in
                        VStack(spacing: 4) {
                            TVRemoteImage(url: TVImageMemory.https(p.image))
                                .frame(width: 56, height: 56)
                                .clipShape(.circle)
                            Text(p.name).font(.caption).lineLimit(2).multilineTextAlignment(.center)
                            Text("\(p.count) shows").font(.caption2).foregroundStyle(.secondary)
                        }
                        .frame(width: 72)
                    }
                }
            }
        }
        .card()
    }

    @ViewBuilder
    private func showList(_ title: String, _ shows: [ShowSnapshot], detail: @escaping (ShowSnapshot) -> String) -> some View {
        if !shows.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                ForEach(shows.prefix(10)) { show in
                    NavigationLink(value: TVRoute.show(show.id)) {
                        HStack {
                            TVPoster(url: show.image?.best, name: show.name, width: 30)
                            Text(show.name).lineLimit(1)
                            Spacer()
                            Text(detail(show)).foregroundStyle(.secondary)
                        }
                        .font(.subheadline)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .card()
        }
    }

    private func funFacts(_ s: TVStats) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Fun Facts").font(.headline)
            ForEach(s.funFacts, id: \.self) { fact in
                Label(fact, systemImage: "sparkles").font(.subheadline)
            }
        }
        .card()
    }
}

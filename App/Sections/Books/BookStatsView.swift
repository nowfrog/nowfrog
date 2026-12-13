import SwiftUI
import Charts
import NowfrogCore

/// Reading statistics (design 6b): books finished per month and year, pages per day, streaks, favourite
/// authors and genres, and the recent activity. Built from the books and `Documents/Books/activity.jsonl`.
struct BookStatsView: View {
    let open: (Book) -> Void
    var pagePicker: Binding<BooksTab>?
    @Environment(AppEnvironment.self) private var env
    @State private var stats: ReadingStats?
    @State private var recent: [ActivityEvent] = []

    var body: some View {
        let model = env.books
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PageSearchField()
                if let pagePicker {
                    SectionPagePicker(title: "View", selection: pagePicker)
                }
                BookStatsBar(stats: model.stats)
                if let stats {
                    highlights(stats)
                    monthlyChart(stats)
                    pagesChart(stats)
                    byYear(stats)
                    ranking("Top Authors", stats.topAuthors)
                    ranking("Top Genres", stats.topGenres)
                }
                readingNow
                if !recent.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Recent Activity").font(.headline)
                        ForEach(recent) { e in
                            Button {
                                if let b = model.book(e.itemId) { open(b) }
                            } label: {
                                BookActivityRow(event: e)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .card()
                }
            }
            .padding(.horizontal, MediaLayout.margin)
            .padding(.top, 4)
            .padding(.bottom, 32)
        }
        .background(Color(.systemGroupedBackground))
        .refreshable { await model.refresh() }
        .task(id: model.library) {
            stats = await model.readingStats()
            recent = await model.recentActivity(limit: 20)
        }
    }

    private func highlights(_ s: ReadingStats) -> some View {
        let cells: [(String, String, String)] = [
            ("\(s.finishedThisYear)", "Read this year", "checkmark.seal.fill"),
            ("\(s.pagesLast30Days)", "Pages, 30 days", "doc.text.fill"),
            ("\(s.currentStreak)", s.currentStreak == 1 ? "Day streak" : "Days streak", "flame.fill"),
            ("\(s.longestStreak)", "Longest streak", "trophy.fill"),
            (s.averageRating.map { String(format: "%.1f", $0) } ?? "–", "Average rating", "star.fill"),
            (s.pagesRead >= 1000 ? String(format: "%.1fk", Double(s.pagesRead) / 1000) : "\(s.pagesRead)", "Pages read", "books.vertical.fill"),
        ]
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            ForEach(cells.indices, id: \.self) { i in
                HStack(spacing: 10) {
                    Image(systemName: cells[i].2).foregroundStyle(Color(hex: 0xf2a23a)).font(.title3)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(cells[i].0).font(.title3.weight(.bold)).monospacedDigit()
                        Text(cells[i].1).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(12)
                .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 16, style: .continuous))
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func monthlyChart(_ s: ReadingStats) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Books Finished").font(.headline)
            Text("Last 12 months").font(.caption).foregroundStyle(.secondary)
            Chart(s.monthly, id: \.start) { m in
                BarMark(x: .value("Month", m.start, unit: .month), y: .value("Books", m.count))
                    .foregroundStyle(Color(hex: 0xf2a23a))
                    .cornerRadius(4)
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .month, count: 2)) { _ in
                    AxisValueLabel(format: .dateTime.month(.abbreviated))
                }
            }
            .chartYAxis { AxisMarks(position: .leading) }
            .frame(height: 160)
        }
        .card()
    }

    private func pagesChart(_ s: ReadingStats) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Pages per Day").font(.headline)
                Spacer()
                Text("Today \(s.pagesToday)").font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
            }
            Text("Last 30 days, from your page updates").font(.caption).foregroundStyle(.secondary)
            Chart(s.pagesByDay, id: \.start) { d in
                BarMark(x: .value("Day", d.start, unit: .day), y: .value("Pages", d.pages))
                    .foregroundStyle(.blue)
                    .cornerRadius(2)
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                    AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                }
            }
            .chartYAxis { AxisMarks(position: .leading) }
            .frame(height: 140)
        }
        .card()
    }

    @ViewBuilder private func byYear(_ s: ReadingStats) -> some View {
        let years = s.finishedByYear.keys.sorted(by: >)
        if !years.isEmpty || s.undatedFinished > 0 {
            VStack(alignment: .leading, spacing: 8) {
                Text("By Year").font(.headline)
                ForEach(years, id: \.self) { y in
                    LabeledContent(String(y), value: "\(s.finishedByYear[y] ?? 0)")
                }
                if s.undatedFinished > 0 {
                    LabeledContent("No date", value: "\(s.undatedFinished)")
                        .foregroundStyle(.secondary)
                }
            }
            .card()
        }
    }

    @ViewBuilder private func ranking(_ title: String, _ items: [ReadingStats.Count]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                let top = items.first?.count ?? 1
                ForEach(items, id: \.name) { item in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(item.name).font(.subheadline).lineLimit(1)
                            Spacer()
                            Text("\(item.count)").font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                        }
                        GeometryReader { geo in
                            Capsule().fill(Color(hex: 0xf2a23a).opacity(0.75))
                                .frame(width: max(6, geo.size.width * CGFloat(item.count) / CGFloat(max(1, top))))
                        }
                        .frame(height: 5)
                    }
                }
            }
            .card()
        }
    }

    @ViewBuilder private var readingNow: some View {
        let model = env.books
        let reading = model.library.books.filter { $0.status == .reading }
        if !reading.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Reading Now").font(.headline)
                ForEach(reading) { b in
                    Button { open(b) } label: {
                        HStack(spacing: 12) {
                            BookCoverView(book: b, maxPixel: 120, cornerRadius: 4).frame(width: 40, height: 60)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(b.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                                if let p = b.progress {
                                    ProgressView(value: p).tint(.blue)
                                    Text("Page \(b.lastReadingPage) of \(b.pageCount)").font(.caption).foregroundStyle(.secondary)
                                } else if b.lastReadingPage > 0 {
                                    Text("Page \(b.lastReadingPage)").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .card()
        }
    }
}

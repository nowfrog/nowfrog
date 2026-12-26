import SwiftUI
import UIKit
import NowfrogCore

extension TimeSpentCategory {
    var symbol: String {
        switch self {
        case .tv: return "tv"
        case .movies: return "film"
        case .games: return "gamecontroller.fill"
        case .books: return "book.closed.fill"
        case .videos: return "play.rectangle.fill"
        case .rss: return "dot.radiowaves.up.forward"
        case .music: return "music.note"
        }
    }

    /// The section's colour.
    @MainActor var color: Color {
        switch self {
        case .tv: return SectionRegistry.entry(.tvShows).tint[0]
        case .movies: return SectionRegistry.entry(.movies).tint[0]
        case .games: return SectionRegistry.entry(.games).tint[0]
        case .books: return SectionRegistry.entry(.books).tint[0]
        case .videos: return Color(hex: 0xff3b30)
        case .rss: return SectionRegistry.entry(.rss).tint[0]
        case .music: return Color(hex: 0xfa2d48)
        }
    }
}

extension TimeSpentFilter {
    var title: String {
        switch self {
        case .all: return "All"
        case .category(let c): return c.title
        }
    }

    @MainActor var color: Color {
        switch self {
        case .all: return LifeClockPalette.colors[1]
        case .category(let c): return c.color
        }
    }

    static let choices: [TimeSpentFilter] = [.all] + TimeSpentCategory.allCases.map { .category($0) }
}

/// The small rounded category icon.
struct TimeSpentIcon: View {
    let category: TimeSpentCategory
    var size: CGFloat = 26

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(category.color.gradient)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: category.symbol)
                    .font(.system(size: size * 0.48, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)
    }
}

/// Life Clock › Time Spent: one big number (the dedicated total as a span of life) and its share of the time lived,
/// the time lived as three segments (sleep, content, yours), one row per category with a proportional bar, the
/// categories without time on one line, one encouraging line, and music apart at the bottom. Every explanation is
/// in the ⓘ sheet.
struct TimeSpentSection: View {
    let ledger: TimeSpentLedger
    let clock: LifeClock
    let now: Date
    var youtube: YouTubeDaily?
    @State private var showInfo = false

    var body: some View {
        let composition = TimeSpentComposition.make(ledger: ledger, clock: clock, now: now)
        let overview = TimeSpentOverview(ledger: ledger)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("TIME SPENT")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(TimeSpentFormat.span(ledger.dedicatedTotal))
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                    Text("of your life")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                Text("\(TimeSpentFormat.percent(composition.contentShare)) of your time lived")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(LifeClockPalette.gradient)
            }
            .monospacedDigit()
            .accessibilityElement(children: .combine)

            TimeSpentCompositionView(composition: composition)

            if !overview.rows.isEmpty {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 9) {
                    ForEach(overview.rows) { row in
                        GridRow {
                            HStack(spacing: 8) {
                                TimeSpentIcon(category: row.category, size: 22)
                                Text(row.category.title)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                            }
                            Text(TimeSpentFormat.rowAmount(row.minutes, row.category))
                                .font(.subheadline)
                                .monospacedDigit()
                                .lineLimit(1)
                                .gridColumnAlignment(.trailing)
                            TimeSpentMiniBar(fraction: row.fraction, color: row.category.color)
                        }
                    }
                }
            }

            if let measuring = overview.measuringLine {
                Text(measuring)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let line = TimeSpentInsights.line(composition, week: ledger.week(.all, now: now)) {
                    Text("“\(line)”")
                        .font(.subheadline.italic())
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button {
                    showInfo = true
                } label: {
                    Image(systemName: "info.circle")
                        .font(.body)
                }
                .accessibilityLabel("How these numbers are worked out")
            }

            if overview.music > 0 {
                Label("Music: \(TimeSpentFormat.hours(overview.music)), alongside other things", systemImage: TimeSpentCategory.music.symbol)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .sheet(isPresented: $showInfo) {
            TimeSpentInfoSheet(lines: TimeSpentNotes.lines(ledger: ledger, youtube: youtube))
                .presentationDetents([.medium, .large])
        }
    }
}

/// A category's share of the biggest category.
struct TimeSpentMiniBar: View {
    let fraction: Double
    let color: Color
    var width: CGFloat = 72

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(Color.primary.opacity(0.07))
            Capsule()
                .fill(color.gradient)
                // a sliver stays visible however small
                .frame(width: max(3, width * min(1, max(0, fraction))))
        }
        .frame(width: width, height: 6)
        .accessibilityHidden(true)
    }
}

/// The ⓘ sheet: every estimate and every number that needs a word.
struct TimeSpentInfoSheet: View {
    let lines: [String]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(lines, id: \.self) { line in
                        Text(line).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    }
                } footer: {
                    Text("Everything is worked out on this phone from your own sections; the YouTube totals come from your Google Takeout export on Google Drive, read by this app.")
                }
            }
            .navigationTitle("About these numbers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

extension TimeSpentComposition.Segment {
    var title: String {
        switch kind {
        case .sleep: return "Sleep"
        case .content: return "Content"
        case .yours: return "Yours"
        }
    }

    @MainActor var color: Color {
        switch kind {
        case .sleep: return Color(hex: 0x5e5ce6).opacity(0.55)
        case .content: return LifeClockPalette.colors[1]
        case .yours: return LifeClockPalette.colors[0]
        }
    }
}

/// The time lived since birth as one bar of three segments, labelled inside (no legend): ~sleep, content, and the
/// rest, which is yours. Music runs alongside other things, so it is never in the bar.
struct TimeSpentCompositionView: View {
    let composition: TimeSpentComposition

    var body: some View {
        let segments = composition.bar
        GeometryReader { proxy in
            let width = proxy.size.width
            let gap: CGFloat = 1.5
            let widths = segments.map { max(3, width * $0.share - gap) }
            ZStack(alignment: .leading) {
                HStack(spacing: gap) {
                    ForEach(Array(segments.enumerated()), id: \.element.id) { i, s in
                        Rectangle().fill(s.color).frame(width: widths[i])
                    }
                }
                .frame(width: width, alignment: .leading)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                // labels: inside their segment when it is wide enough; a thin content sliver is labelled just after it
                ForEach(Array(segments.enumerated()), id: \.element.id) { i, s in
                    let start = widths.prefix(i).reduce(0) { $0 + $1 + gap }
                    let label = Text(s.title)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .fixedSize()
                    if s.kind == .yours {
                        label.frame(width: width - 8, alignment: .trailing)
                    } else if widths[i] >= 54 {
                        label.offset(x: start + 6)
                    } else if s.kind == .content {
                        label.offset(x: start + widths[i] + 4)
                    }
                }
            }
        }
        .frame(height: 24)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Your time lived")
        .accessibilityValue(segments.map { "\($0.title) \(TimeSpentFormat.percent($0.share))" }.joined(separator: ", "))
    }
}

/// "This week": hours per category against the same days of the previous eight weeks.
struct TimeSpentWeekSection: View {
    let ledger: TimeSpentLedger
    let now: Date

    var body: some View {
        let all = ledger.week(.all, now: now)
        VStack(alignment: .leading, spacing: 12) {
            Text("THIS WEEK")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(TimeSpentFormat.hours(all.minutes))
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                if let change = TimeSpentFormat.change(all) {
                    Text(change)
                        .font(.headline)
                        .foregroundStyle(changeColor(all))
                }
            }
            .monospacedDigit()
            Text("Compared with the same days of the last 8 weeks · usually \(TimeSpentFormat.hours(all.averageWeek)) a week")
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(TimeSpentCategory.allCases) { c in
                let w = ledger.week(.category(c), now: now)
                if w.minutes > 0 || w.averageWeek > 0 {
                    TimeSpentWeekRow(category: c, week: w)
                }
            }
        }
    }
}

struct TimeSpentWeekRow: View {
    let category: TimeSpentCategory
    let week: TimeSpentWeek

    var body: some View {
        HStack(spacing: 10) {
            TimeSpentIcon(category: category, size: 22)
            Text(category.title).font(.subheadline)
            Spacer(minLength: 8)
            Text(([TimeSpentFormat.hours(week.minutes)] + [TimeSpentFormat.change(week)].compactMap { $0 }).joined(separator: " · "))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}

private func changeColor(_ w: TimeSpentWeek) -> Color {
    guard let c = w.change else { return .secondary }
    return c > 0.05 ? .orange : c < -0.05 ? .green : .secondary
}

/// What a selected year of age (grid row) went on.
struct TimeSpentRowSummary: View {
    let numbers: [TimeSpentCategory: Double]

    var body: some View {
        let shown = TimeSpentCategory.allCases.filter { (numbers[$0] ?? 0) > 0 }
        if shown.isEmpty {
            Text("No dated time spent that year.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else {
            let total = TimeSpentCategory.dedicated.reduce(0) { $0 + (numbers[$1] ?? 0) }
            VStack(alignment: .leading, spacing: 6) {
                Text("\(TimeSpentFormat.hours(total)) of dedicated time")
                    .font(.subheadline.weight(.semibold))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), alignment: .leading)], alignment: .leading, spacing: 6) {
                    ForEach(shown) { c in
                        HStack(spacing: 6) {
                            Image(systemName: c.symbol).foregroundStyle(c.color).frame(width: 18)
                            Text(TimeSpentFormat.amount(numbers[c] ?? 0, c)).lineLimit(1).minimumScaleFactor(0.7)
                        }
                        .font(.footnote)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(c.title): \(TimeSpentFormat.amount(numbers[c] ?? 0, c))")
                    }
                }
            }
            .monospacedDigit()
        }
    }
}

/// Today card: this week's hours against the usual, the busiest categories. Opens the Life Clock.
struct TodayTimeSpentCard: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        if let ledger = env.timeSpent.ledger {
            let now = Date()
            let all = ledger.week(.all, now: now)
            let weeks = Dictionary(uniqueKeysWithValues: TimeSpentCategory.allCases.map { ($0, ledger.week(.category($0), now: now)) })
            let rows = TimeSpentCategory.allCases
                .filter { (weeks[$0]?.minutes ?? 0) > 0 }
                .sorted { (weeks[$0]?.minutes ?? 0) > (weeks[$1]?.minutes ?? 0) }
            TodayCardFrame(card: .timeSpent, summary: "This week") {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(TimeSpentFormat.hours(all.minutes))
                        .font(.system(.title, design: .rounded).weight(.bold))
                    if let change = TimeSpentFormat.change(all) {
                        Text(change).font(.headline).foregroundStyle(changeColor(all))
                    }
                    Spacer()
                }
                .monospacedDigit()
                .accessibilityElement(children: .combine)
                if rows.isEmpty {
                    Text("Nothing yet this week.").font(.subheadline).foregroundStyle(.secondary)
                } else {
                    ForEach(Array(rows.prefix(3))) { c in
                        if let w = weeks[c] { TimeSpentWeekRow(category: c, week: w) }
                    }
                }
            }
        }
    }
}

/// Today's YouTube row (Google Takeout on Drive, imported by the app): "Importing YouTube history… 2/3 files" while it
/// runs; "New YouTube data imported · 412 views · Time Spent updated" once per import, opening Time Spent (Life
/// Clock); or, after 70 days without a new export, a gentle reminder to check that Takeout's 2-month export is still
/// on. Counts only: never in widgets or Spotlight. The ✕ dismisses it (an import: seen; the reminder: until the next
/// import).
struct YouTubeImportTodayRow: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let model = env.timeSpent
        if let card = model.youtubeImportCard {
            HStack(alignment: .center, spacing: 10) {
                switch card {
                case .imported:
                    NavigationLink {
                        LifeClockView()
                    } label: {
                        label(card, chevron: true)
                    }
                    .buttonStyle(.plain)
                    .simultaneousGesture(TapGesture().onEnded { model.openedYouTubeImport(card) })
                    .accessibilityHint("Opens Time Spent")
                case .importing, .stale:
                    label(card, chevron: false)
                }
                if case .importing = card {
                    ProgressView()
                } else {
                    Button {
                        withAnimation { model.dismissYouTubeImport(card) }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 28)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss")
                }
            }
            .card()
        }
    }

    private func label(_ card: YouTubeImportCard, chevron: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: card.symbol)
                .font(.title3)
                .foregroundStyle(card.tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(card.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(card.detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if chevron {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

private extension YouTubeImportCard {
    var symbol: String {
        switch self {
        case .importing: return "arrow.down.circle"
        case .imported: return "play.rectangle.fill"
        case .stale: return "calendar.badge.clock"
        }
    }

    var tint: Color {
        switch self {
        case .importing: return .secondary
        case .imported: return .red
        case .stale: return .orange
        }
    }
}

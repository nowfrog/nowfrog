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

/// Life Clock › Time Spent: the dedicated total as a span of life and a share of the time lived, music beside it,
/// one row per category, and the limits.
struct TimeSpentSection: View {
    let ledger: TimeSpentLedger
    let clock: LifeClock
    let now: Date

    var body: some View {
        let total = ledger.dedicatedTotal
        let music = ledger.total(.music)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("TIME SPENT")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                NavigationLink {
                    TimeLimitsView()
                } label: {
                    Label("Limits", systemImage: "bell.badge")
                        .font(.subheadline.weight(.semibold))
                }
            }
            let composition = TimeSpentComposition.make(ledger: ledger, clock: clock, now: now)
            TimeSpentCompositionView(composition: composition)
            let lines = TimeSpentInsights.lines(composition, week: ledger.week(.all, now: now), weeksLeft: clock.weeksLeft(at: now))
            if !lines.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(lines, id: \.self) { line in
                        Text(line).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(TimeSpentFormat.span(total))
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                    Text("of your life")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                Text("\(TimeSpentFormat.percent(ledger.shareOfLife(clock: clock, now: now))) of the time lived")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(LifeClockPalette.gradient)
                if music > 0 {
                    Label("Music \(TimeSpentFormat.span(music)) more, not in the total", systemImage: TimeSpentCategory.music.symbol)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .monospacedDigit()
            .accessibilityElement(children: .combine)

            VStack(spacing: 10) {
                ForEach(TimeSpentCategory.allCases) { c in
                    let minutes = ledger.total(c)
                    if minutes > 0 || c.isDedicated {
                        if c == .music { Divider() }
                        HStack(spacing: 10) {
                            TimeSpentIcon(category: c)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(c.title).font(.subheadline.weight(.semibold))
                                if let note = note(c, minutes: minutes) {
                                    Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            Spacer(minLength: 8)
                            Text(minutes > 0 ? TimeSpentFormat.amount(minutes, c) : "—")
                                .font(.subheadline)
                                .foregroundStyle(minutes > 0 ? .primary : .secondary)
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }

            Text("Sleep is estimated at 8 hours a day and books at 1.5 minutes a page. YouTube & Shorts (videos in Saved) and RSS are measured in nowfrog from this version on. Music plays while you do other things, so it is not in the total.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func note(_ c: TimeSpentCategory, minutes: Double) -> String? {
        switch c {
        case .books: return "Estimate"
        case .videos, .rss: return minutes > 0 ? nil : "Measured from now on"
        case .music: return "Not counted"
        default:
            let undated = ledger.undated(c)
            return undated > 0 && undated < minutes ? "\(TimeSpentFormat.hours(undated)) without a date" : nil
        }
    }
}

extension TimeSpentComposition.Slice {
    var title: String {
        switch kind {
        case .sleep: return "Sleep"
        case .category(let c): return c.title
        case .rest: return "Everything else"
        }
    }

    @MainActor var color: Color {
        switch kind {
        case .sleep: return Color(hex: 0x5e5ce6).opacity(0.55)
        case .category(let c): return c.color
        case .rest: return LifeClockPalette.colors[0]
        }
    }
}

/// The time lived since birth as one stacked bar: ~sleep, each content category, everything else (living, work,
/// people); music runs alongside, so it is a thin bar under the main one, not a slice of it.
struct TimeSpentCompositionView: View {
    let composition: TimeSpentComposition

    var body: some View {
        let slices = composition.slices
        VStack(alignment: .leading, spacing: 8) {
            Text("YOUR TIME LIVED")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            GeometryReader { proxy in
                let width = proxy.size.width
                HStack(spacing: 1.5) {
                    ForEach(slices) { slice in
                        Rectangle()
                            .fill(slice.color)
                            // a sliver stays visible however small
                            .frame(width: slice.minutes > 0 ? max(3, width * slice.share - 1.5) : 0)
                    }
                }
                .frame(width: width, alignment: .leading)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .frame(height: 22)
            if composition.music > 0 {
                GeometryReader { proxy in
                    Capsule()
                        .fill(TimeSpentCategory.music.color.opacity(0.8))
                        .frame(width: max(3, proxy.size.width * min(1, composition.musicShare)))
                }
                .frame(height: 4)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading, spacing: 4) {
                ForEach(slices) { slice in
                    HStack(spacing: 5) {
                        Circle().fill(slice.color).frame(width: 8, height: 8)
                        Text("\(slice.isEstimate ? "~" : "")\(slice.title) \(TimeSpentFormat.percent(slice.share))")
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                }
                if composition.music > 0 {
                    HStack(spacing: 5) {
                        Capsule().fill(TimeSpentCategory.music.color).frame(width: 10, height: 4)
                        Text("Music alongside \(TimeSpentFormat.percent(composition.musicShare))")
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Your time lived")
        .accessibilityValue(slices.map { "\($0.title) \(TimeSpentFormat.percent($0.share))" }.joined(separator: ", "))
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

/// Limits per category or total, per day or per week. All off until turned on; one notification per period.
struct TimeLimitsView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var permission: NotificationPermission?

    var body: some View {
        let model = env.timeSpent
        List {
            if permission == .denied {
                Section {
                    Button("Notifications are off for nowfrog: open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                }
            }
            ForEach(TimeLimitTarget.all, id: \.key) { target in
                Section {
                    ForEach(TimeLimit.Period.allCases, id: \.self) { period in
                        TimeLimitRow(limit: model.limits.limit(target, period)) { model.setLimit($0) }
                    }
                } header: {
                    HStack(spacing: 6) {
                        if case .category(let c) = target {
                            Image(systemName: c.symbol).foregroundStyle(c.color)
                        } else {
                            Image(systemName: "hourglass").foregroundStyle(LifeClockPalette.gradient)
                        }
                        Text(target == .total ? "Total (without music)" : target.title)
                    }
                } footer: {
                    if target == .total {
                        Text("Off unless you turn them on. When a limit is reached nowfrog sends one notification for that day or week. TV episodes and movies count when you mark them watched, games when you log a session, videos and RSS as you watch and read.")
                    }
                }
            }
        }
        .navigationTitle("Limits")
        .navigationBarTitleDisplayMode(.inline)
        .task { permission = await MilestoneLocalNotifications.permission() }
    }
}

private struct TimeLimitRow: View {
    let limit: TimeLimit
    let change: (TimeLimit) -> Void

    var body: some View {
        let step = limit.period == .day ? 15 : 60
        let range = limit.period == .day ? 15...(24 * 60) : 60...(7 * 24 * 60)
        Toggle(limit.period == .day ? "Daily limit" : "Weekly limit", isOn: Binding(
            get: { limit.isOn },
            set: { on in var l = limit; l.isOn = on; change(l) }))
        if limit.isOn {
            Stepper(value: Binding(get: { limit.minutes }, set: { m in var l = limit; l.minutes = m; change(l) }),
                    in: range, step: step) {
                Text("\(TimeSpentFormat.span(Double(limit.minutes))) \(limit.period == .day ? "a day" : "a week")")
                    .monospacedDigit()
            }
        }
    }
}

// MARK: Today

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

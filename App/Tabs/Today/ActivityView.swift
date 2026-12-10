import SwiftUI
import NowfrogCore

/// Music's plays per day, saved whenever the music library is open so the map has them on the next launch too.
struct ActivityMusicDays: Codable, Sendable {
    struct Day: Codable, Sendable {
        var at: Date
        var count: Int
    }
    var days: [Day]
    var updatedAt: Date
}

/// Everything the Activity screen counts: each section's `activity.jsonl` over the last year (never the Diary's, never
/// imports or first syncs, see `ActivityCounting`), plus Music's counted plays, which live in the music library. Read off the main thread.
@MainActor @Observable
final class ActivityModel {
    private(set) var stamps: [ActivityStamp] = []
    private(set) var loaded = false
    private(set) var loadedAt: Date?

    /// Today's card: read again only when the last read is over a minute old.
    func refresh(_ env: AppEnvironment) async {
        if let at = loadedAt, Date().timeIntervalSince(at) < 60 { return }
        await load(env)
    }

    /// The logs counted: Today's folders plus Finance and Wardrobe. Journal, ExploreIT and SmileAI are never read.
    static func directories(_ folders: LocalFolders) -> [URL] {
        (TodayModel.activityFolders + [.finance]).map { folders.url($0) }
            + [folders.url(.wardrobeItems).deletingLastPathComponent()]
    }

    static let musicCacheName = "activity-music"

    func load(_ env: AppEnvironment) async {
        let dirs = Self.directories(env.folders)
        let cache = JSONFileStore(directory: env.folders.stateDirectory)
        let library = env.music?.library
        let name = Self.musicCacheName
        let calendar = Calendar.autoupdatingCurrent
        let since = calendar.date(byAdding: .day, value: -380, to: Date()) ?? Date().addingTimeInterval(-380 * 86_400)

        var music: [ActivityStamp] = []
        if let library, let times = try? await library.countedPlayTimes(sinceMs: Int64(since.timeIntervalSince1970 * 1000)) {
            let dates = times.map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) }
            music = ActivityStamp.daily(dates, section: .music, kind: .listened, calendar: calendar)
            let days = ActivityMusicDays(days: music.map { .init(at: $0.at, count: $0.count) }, updatedAt: Date())
            Task.detached(priority: .utility) { try? cache.write(days, name: name) }
        }
        let fromLibrary = library != nil
        let logged = await Task.detached(priority: .userInitiated) { () -> [ActivityStamp] in
            var out: [ActivityStamp] = []
            for dir in dirs {
                let events = (try? ActivityLog(directory: dir).read().events) ?? []
                // Imports, first syncs and bulk bursts are left out (whole log first: a burst can straddle `since`).
                out += ActivityStamp.counted(events).filter { $0.at >= since }
            }
            if !fromLibrary, let saved = try? cache.read(ActivityMusicDays.self, name: name) {
                out += saved.days.filter { $0.at >= since }
                    .map { ActivityStamp(section: .music, kind: .listened, title: nil, at: $0.at, count: $0.count) }
            }
            return out
        }.value
        stamps = logged + music
        loaded = true
        loadedAt = Date()
    }
}

/// Activity: a year of recorded actions as a GitHub-style map, a day's breakdown by section, and what a count means.
struct ActivityView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var model = ActivityModel()
    @State private var selected: Date?

    private let calendar = Calendar.autoupdatingCurrent

    var body: some View {
        let map = ActivityHeatmap.make(model.stamps, now: Date(), calendar: calendar)
        let day = selected ?? calendar.startOfDay(for: Date())
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                summary(map)
                VStack(alignment: .leading, spacing: 10) {
                    ActivityHeatmapGrid(map: map, calendar: calendar, selected: day) { selected = $0 }
                    legend
                }
                .card()
                dayCard(day)
                explanation
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Activity")
        .task { await model.load(env) }
        .refreshable { await model.load(env) }
    }

    private func summary(_ map: ActivityHeatmap) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(map.total.formatted()) action\(map.total == 1 ? "" : "s") in the last year")
                .font(.title3.weight(.semibold))
            Group {
                if let b = map.busiest {
                    let days = "\(map.activeDays) active day" + (map.activeDays == 1 ? "" : "s")
                    let when = b.date.formatted(.dateTime.day().month(.abbreviated).year())
                    Text(days + " · busiest " + when + " (\(b.count))")
                } else if model.loaded {
                    Text("Nothing recorded yet.")
                } else {
                    Text("Reading the sections' logs…")
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 4)
    }

    private var legend: some View {
        HStack(spacing: 4) {
            Spacer()
            Text("Less").font(.caption2).foregroundStyle(.secondary)
            ForEach(0..<5, id: \.self) { level in
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(ActivityHeatmapGrid.color(level))
                    .frame(width: 11, height: 11)
            }
            Text("More").font(.caption2).foregroundStyle(.secondary)
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private func dayCard(_ day: Date) -> some View {
        let rows = ActivityHeatmap.breakdown(model.stamps, day: day, calendar: calendar)
        let total = rows.reduce(0) { $0 + $1.count }
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(day.formatted(.dateTime.weekday(.wide).day().month(.wide).year()))
                    .font(.headline)
                Spacer(minLength: 8)
                Text(total == 1 ? "1 action" : "\(total) actions")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if rows.isEmpty {
                Text(model.loaded ? "Nothing recorded on this day." : "Loading…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(rows) { row in
                    ActivitySectionRow(row: row)
                }
            }
        }
        .card()
    }

    private var explanation: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("What a count means").font(.headline)
            Text("Each square is a day. One recorded action counts 1: a track played in Music, an episode marked watched, a film rated, a book's progress updated, a game session, a transaction, a subscription paid, a reminder completed, a counter tap, a memo recorded, an outfit worn, an item listed or sold, a post published, an article starred.")
            Text("The darker the square, the more actions that day, compared with your busiest day. Tap a square to see that day by section.")
            Text("Imports and first syncs are not counted: a library, inventory or history brought in at once is not something you did that day.")
            Text("The Diary (Journal, ExploreIT, SmileAI) is never counted here.")
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

/// One section's line in a day's breakdown: badge, name, count, what kinds of actions, and on what.
private struct ActivitySectionRow: View {
    let row: ActivityHeatmap.SectionCount

    var body: some View {
        let entry = SectionRegistry.entry(row.section)
        HStack(alignment: .top, spacing: 12) {
            TabBadge(tab: .section(row.section))
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(entry.title).font(.body.weight(.semibold))
                    Spacer(minLength: 8)
                    Text("\(row.count)").font(.headline).monospacedDigit()
                }
                Text(row.kinds.map { "\($0.count) \(Self.label($0.kind))" }.joined(separator: " · "))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                // Finance stays private: how many, never on what.
                if row.section != .finance, !row.titles.isEmpty {
                    Text(row.titles.joined(separator: ", "))
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                        .lineLimit(2)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// "priceChanged" → "price changed"; no kind → "actions".
    static func label(_ kind: ActivityKind?) -> String {
        guard let raw = kind?.rawValue, !raw.isEmpty else { return "actions" }
        var out = ""
        for ch in raw {
            if ch.isUppercase { out += " " + ch.lowercased() } else { out.append(ch) }
        }
        return out
    }
}

/// The map itself: weekday labels at the left edge, month labels on top, one square per day, newest week at the right
/// edge. The squares are sized from the width so the columns on screen fill it exactly; older weeks scroll in from
/// the left (all 53 are shown at once when they fit at 10 pt or more).
struct ActivityHeatmapGrid: View {
    let map: ActivityHeatmap
    let calendar: Calendar
    let selected: Date
    let select: (Date) -> Void

    /// The square size aimed for (kept to 12…16 pt); the real one is stretched to fill the width.
    @ScaledMetric(relativeTo: .caption2) private var preferredCell: CGFloat = 13
    @ScaledMetric(relativeTo: .caption2) private var labelWidth: CGFloat = 26
    @ScaledMetric(relativeTo: .caption2) private var monthHeight: CGFloat = 14
    @State private var width: CGFloat = 0
    private let gap: CGFloat = 3
    private let labelGap: CGFloat = 6

    static func color(_ level: Int) -> Color {
        switch level {
        case 0: return Color(.systemFill)
        case 1: return Color(hex: 0x9be9a8)
        case 2: return Color(hex: 0x40c463)
        case 3: return Color(hex: 0x30a14e)
        default: return Color(hex: 0x216e39)
        }
    }

    /// The preferred square, Dynamic Type included, kept between 12 and 16 pt.
    static func preferred(_ scaled: CGFloat) -> Double {
        Swift.min(Swift.max(Double(scaled), 12), 16)
    }

    var body: some View {
        let fit = ActivityHeatmapFit.make(width: Double(width - labelWidth - labelGap), total: map.weeks.count,
                                          preferred: Self.preferred(preferredCell), gap: Double(gap))
        let cell = CGFloat(fit.cell)
        HStack(alignment: .top, spacing: labelGap) {
            weekdayLabels(cell: cell)
            ScrollView(.horizontal, showsIndicators: false) {
                VStack(alignment: .leading, spacing: gap) {
                    months(cell: cell, width: CGFloat(fit.contentWidth))
                    columns(cell: cell)
                }
            }
            .defaultScrollAnchor(.trailing)
            .scrollDisabled(!fit.scrolls)
            // A new fit (rotation, Dynamic Type) starts again at the newest week.
            .id(fit.visible)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .opacity(width > 0 ? 1 : 0)
    }

    /// Every other weekday, as on GitHub, in a column of fixed width (a flexible one took half the card).
    private func weekdayLabels(cell: CGFloat) -> some View {
        let order = ActivityHeatmap.weekdayOrder(calendar)
        return VStack(alignment: .trailing, spacing: gap) {
            Color.clear.frame(width: labelWidth, height: monthHeight)
            ForEach(0..<7, id: \.self) { r in
                Text(r % 2 == 1 ? calendar.shortWeekdaySymbols[order[r] - 1] : "")
                    .font(.caption2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .foregroundStyle(.secondary)
                    .frame(width: labelWidth, height: cell, alignment: .trailing)
            }
        }
        .frame(width: labelWidth)
        .accessibilityHidden(true)
    }

    private func columns(cell: CGFloat) -> some View {
        HStack(alignment: .top, spacing: gap) {
            ForEach(map.weeks.indices, id: \.self) { c in
                VStack(spacing: gap) {
                    ForEach(0..<7, id: \.self) { r in
                        square(map.weeks[c][r], cell: cell)
                    }
                }
            }
        }
    }

    private func months(cell: CGFloat, width: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(map.months, id: \.column) { label in
                Text(label.month.formatted(.dateTime.month(.abbreviated)))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .offset(x: CGFloat(label.column) * (cell + gap))
            }
        }
        .frame(width: width, height: monthHeight, alignment: .topLeading)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func square(_ day: ActivityHeatmap.Day?, cell: CGFloat) -> some View {
        if let day {
            let isSelected = day.date == selected
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .fill(Self.color(day.level))
                .frame(width: cell, height: cell)
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .strokeBorder(Color.primary, lineWidth: 1.5)
                    }
                }
                .contentShape(.rect)
                .onTapGesture { select(day.date) }
                .accessibilityElement()
                .accessibilityLabel("\(day.date.formatted(date: .abbreviated, time: .omitted)): \(day.count) action\(day.count == 1 ? "" : "s")")
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction { select(day.date) }
        } else {
            Color.clear.frame(width: cell, height: cell)
        }
    }
}

/// Today's Activity card: the newest weeks that fit the card's width (about 18 on an iPhone), squares stretched to
/// fill it exactly, no labels, today outlined. Colours match the Activity page (same year-long scale).
struct ActivityHeatmapStrip: View {
    let stamps: [ActivityStamp]
    let calendar: Calendar

    @ScaledMetric(relativeTo: .caption2) private var preferredCell: CGFloat = 13
    @State private var width: CGFloat = 0
    private let gap: CGFloat = 3

    var body: some View {
        let year = ActivityHeatmap.make(stamps, now: Date(), calendar: calendar)
        let fit = ActivityHeatmapFit.make(width: Double(width), total: year.weeks.count,
                                          preferred: ActivityHeatmapGrid.preferred(preferredCell), gap: Double(gap))
        let weeks = Array(year.weeks.suffix(fit.visible))
        let cell = CGFloat(fit.cell)
        let today = calendar.startOfDay(for: Date())
        let shown = weeks.joined().compactMap { $0 }
        let total = shown.reduce(0) { $0 + $1.count }
        HStack(alignment: .top, spacing: gap) {
            ForEach(weeks.indices, id: \.self) { c in
                VStack(spacing: gap) {
                    ForEach(0..<7, id: \.self) { r in
                        square(weeks[c][r], cell: cell, today: today)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 7 * cell + 6 * gap, alignment: .topLeading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .opacity(width > 0 ? 1 : 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Activity map, last \(weeks.count) weeks: \(total) action\(total == 1 ? "" : "s")")
    }

    @ViewBuilder private func square(_ day: ActivityHeatmap.Day?, cell: CGFloat, today: Date) -> some View {
        if let day {
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .fill(ActivityHeatmapGrid.color(day.level))
                .frame(width: cell, height: cell)
                .overlay {
                    if day.date == today {
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .strokeBorder(Color.primary, lineWidth: 1.5)
                    }
                }
        } else {
            Color.clear.frame(width: cell, height: cell)
        }
    }
}

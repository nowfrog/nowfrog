import SwiftUI
import Charts
import NowfrogCore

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

/// A tile that opens what its number is made of; without a route, just the tile.
struct GameStatLink: View {
    let value: String
    let title: String
    var compact = false
    let route: GameRoute?

    var body: some View {
        if let route {
            NavigationLink(value: route) { GameStatTile(value: value, title: title, compact: compact) }
                .buttonStyle(.plain)
                .accessibilityLabel("\(title), \(value)")
        } else {
            GameStatTile(value: value, title: title, compact: compact)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(title), \(value)")
        }
    }
}

/// Three tiles per row, two with the accessibility text sizes.
struct GameStatTiles<Content: View>: View {
    var spacing: CGFloat = 10
    @ViewBuilder let content: Content
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: spacing), count: typeSize.isAccessibilitySize ? 2 : 3)
        LazyVGrid(columns: columns, spacing: spacing) { content }
    }
}

struct GameStatsHeader: View {
    let title: String
    var seeAll: GameRoute?

    var body: some View {
        HStack {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Spacer()
            if let seeAll {
                NavigationLink("See All", value: seeAll)
                    .font(.subheadline)
                    .tint(GamesPalette.accent)
                    .accessibilityLabel("See all, \(title)")
            }
        }
    }
}

/// A small line ("3 games completed without a date") that opens the games it counts.
struct GameStatNote: View {
    let text: String
    let route: GameRoute?

    var body: some View {
        if let route {
            NavigationLink(value: route) {
                HStack(spacing: 4) {
                    Text(text)
                    Image(systemName: "chevron.right").imageScale(.small).foregroundStyle(.tertiary)
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundStyle(.secondary)
        } else {
            Text(text).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// A name, its bar and its count; opens the games counted.
struct GameCountRow: View {
    let name: String
    let count: Int
    /// The longest bar's count.
    let top: Int
    var color: Color = GamesPalette.accent
    let selection: GameStats.Selection
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if count > 0 {
            NavigationLink(value: GameRoute.stat(selection)) { row.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .accessibilityLabel("\(name), \(GameCountText.games(count))")
        } else {
            row
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(name), \(GameCountText.games(count))")
        }
    }

    @ViewBuilder private var row: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(name)
                    Spacer()
                    Text("\(count)").monospacedDigit().foregroundStyle(.secondary)
                }
                .font(.subheadline)
                bar
            }
            .padding(.vertical, 4)
        } else {
            HStack(spacing: 10) {
                Text(name).font(.subheadline).lineLimit(1).frame(width: 110, alignment: .leading)
                bar
                Text("\(count)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    .frame(minWidth: 34, alignment: .trailing)
            }
            .padding(.vertical, 4)
        }
    }

    private var bar: some View {
        GeometryReader { geo in
            Capsule().fill(color.opacity(0.8))
                .frame(width: count == 0 ? 0 : max(4, geo.size.width * CGFloat(count) / CGFloat(max(top, 1))))
        }
        .frame(height: 10)
    }
}

enum GameCountText {
    static func games(_ n: Int) -> String { n == 1 ? "1 game" : "\(n) games" }
    static func sessions(_ n: Int) -> String { n == 1 ? "1 session" : "\(n) sessions" }
}

struct GameBar: Identifiable, Sendable {
    /// Its position, from 0.
    let id: Int
    let value: Int
    /// Under the bar; empty for none.
    let label: String
    /// For VoiceOver: "May 2026, 3 h".
    let spoken: String
    let route: GameRoute
}

/// Vertical bars that open what they count: the whole column is the target, so a short bar is as easy to tap.
struct GameBarChart: View {
    enum Unit { case games, time }

    let title: String
    let bars: [GameBar]
    let color: Color
    var unit: Unit = .games
    var height: CGFloat = 140

    /// Long times read better in hours.
    private var inHours: Bool { unit == .time && (bars.map(\.value).max() ?? 0) >= 120 }

    var body: some View {
        let scale: Double = inHours ? 60 : 1
        Chart(bars) { bar in
            BarMark(x: .value("Bar", String(bar.id)), y: .value("Value", Double(bar.value) / scale))
                .foregroundStyle(color.gradient)
                .cornerRadius(3)
                .accessibilityHidden(true)
        }
        .chartXScale(domain: bars.map { String($0.id) })
        .chartXAxis {
            AxisMarks(values: bars.filter { !$0.label.isEmpty }.map { String($0.id) }) { mark in
                AxisValueLabel {
                    if let s = mark.as(String.self), let i = Int(s), bars.indices.contains(i) { Text(bars[i].label) }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: unit == .time ? .leading : .trailing, values: .automatic(desiredCount: 4)) { mark in
                AxisGridLine()
                AxisValueLabel {
                    if let v = mark.as(Double.self), let text = axisText(v) { Text(text) }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                if let anchor = proxy.plotFrame, !bars.isEmpty {
                    targets(geo[anchor])
                }
            }
        }
        .frame(height: height)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    /// The bars share the plot's width evenly: one link over each column that has something to open.
    private func targets(_ plot: CGRect) -> some View {
        HStack(spacing: 0) {
            ForEach(bars) { bar in
                if bar.value > 0 {
                    NavigationLink(value: bar.route) {
                        Color.clear.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(bar.spoken)
                } else {
                    Color.clear
                }
            }
        }
        .frame(width: plot.width, height: plot.height)
        .offset(x: plot.minX, y: plot.minY)
    }

    private func axisText(_ v: Double) -> String? {
        switch unit {
        case .games:
            return v == v.rounded() ? String(Int(v)) : nil
        case .time:
            if inHours { return "\(v.formatted()) h" }
            return v == v.rounded() ? "\(Int(v)) min" : nil
        }
    }
}

extension GameStats.Selection {
    var title: String {
        switch self {
        case .all: return "Games"
        case .status(let s): return s.label
        case .favorites: return "Favourites"
        case .withSaves: return "With Saves"
        case .backlogHours: return "Backlog Hours"
        case .rated: return "Rated"
        case .unrated: return "Not Rated"
        case .rating(let n): return "Rating \(n)"
        case .platform(let name), .genre(let name): return name
        case .noPlatform: return "No Platform"
        case .noGenre: return "No Genre"
        case .completedYear(let y): return "Completed in \(y)"
        case .completedMonth(let y, let m): return "Completed in \(GamePeriodText.month(m)) \(y)"
        case .completedUndated: return "Completed, No Date"
        }
    }
}

/// The games behind a number of the Stats page, as many as it says.
struct GameStatGamesView: View {
    let selection: GameStats.Selection
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let games = GameStats.games(env.games.games, tags: env.games.tags, in: selection)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if games.isEmpty {
                    ContentUnavailableView("No Games", systemImage: "gamecontroller").padding(.top, 40)
                } else if let note = note(games) {
                    Text(note).font(.subheadline).foregroundStyle(.secondary)
                }
                GameGrid(games: games)
            }
            .padding(.horizontal, MediaLayout.margin)
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color(.systemGroupedBackground))
        .navigationTitle(selection.title)
        .navigationSubtitle(GameCountText.games(games.count))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func note(_ games: [GameRecord]) -> String? {
        switch selection {
        case .backlogHours:
            let hours = games.compactMap { $0.playtime?.story }.reduce(0, +)
            return "\(hours) h in all, longest first. Backlog games without an expected time are not listed."
        case .rating(let n):
            return n == 1 ? "Ratings up to 1" : "Ratings above \(n - 1), up to \(n)"
        default:
            return nil
        }
    }
}

/// Every genre with its count.
struct GameGenresView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var genres: [GameStats.Count] = []
    @State private var without = 0

    var body: some View {
        let top = max(genres.first?.count ?? 0, without)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(genres) { GameCountRow(name: $0.name, count: $0.count, top: top, selection: .genre($0.name)) }
                if without > 0 {
                    GameCountRow(name: "No genre", count: without, top: top, color: .secondary, selection: .noGenre)
                }
            }
            .card()
            .padding(.horizontal, MediaLayout.margin)
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Genres")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: env.games.libraryRevision) {
            let games = env.games.games, tags = env.games.tags, calendar = env.games.calendar
            let library = await Task.detached(priority: .userInitiated) {
                GameStats.library(games, tags: tags, calendar: calendar)
            }.value
            genres = library.genres
            without = library.noGenre
        }
    }
}

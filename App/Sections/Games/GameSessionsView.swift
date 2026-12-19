import SwiftUI
import NowfrogCore

/// When a game's activity has to be read again: its record changed, or a play session was logged, changed or removed
/// (which leaves the record as it is).
struct GameActivityKey: Equatable {
    let ts: Int64?
    let revision: Int
}

/// The game page's time played: total, number of sessions, last played and the latest sessions.
struct GamePlayTimeCard: View {
    let gameId: String
    /// The game's activity, newest first.
    let events: [ActivityEvent]
    let logSession: () -> Void
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let play = GameStats.play(events, now: Date(), calendar: env.games.calendar)
        let sessions = events.filter { $0.kind == .played }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Play Time").font(.headline)
                Spacer()
                if !sessions.isEmpty {
                    NavigationLink("See All") { GameSessionsView(gameId: gameId) }
                        .font(.subheadline).tint(GamesPalette.accent)
                }
            }
            if let last = sessions.first {
                HStack(spacing: 8) {
                    GameStatTile(value: GameStats.durationText(play.totalMinutes), title: "Total", compact: true)
                    GameStatTile(value: "\(play.sessions)", title: play.sessions == 1 ? "Session" : "Sessions", compact: true)
                    GameStatTile(value: last.at.formatted(date: .abbreviated, time: .omitted), title: "Last played", compact: true)
                }
                ForEach(sessions.prefix(3)) { GameSessionRow(session: $0) }
            } else {
                Text("No sessions logged yet.").font(.subheadline).foregroundStyle(.secondary)
                Button(action: logSession) { Label("Log Session", systemImage: "timer") }
                    .buttonStyle(.bordered)
                    .tint(GamesPalette.accent)
            }
        }
        .card()
    }
}

struct GameSessionRow: View {
    let session: ActivityEvent

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(session.at.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year()))
            Text(session.at.formatted(date: .omitted, time: .shortened)).font(.caption).foregroundStyle(.secondary)
            Spacer()
            Text(GameStats.durationText(GameStats.minutes(session))).monospacedDigit().foregroundStyle(.secondary)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
}

/// Every session of a game by month, newest first. Swipe (or touch and hold) to edit or delete one.
struct GameSessionsView: View {
    let gameId: String
    @Environment(AppEnvironment.self) private var env
    @State private var months: [GameStats.SessionMonth] = []
    @State private var loaded = false
    @State private var logging = false
    @State private var editing: ActivityEvent?
    @State private var deleting: ActivityEvent?

    private var title: String { env.games.game(gameId)?.title ?? months.first?.sessions.first?.title ?? "" }

    var body: some View {
        List {
            if !months.isEmpty {
                Section {
                    LabeledContent("Total", value: GameStats.durationText(months.map(\.minutes).reduce(0, +)))
                    LabeledContent("Sessions", value: "\(months.map(\.sessions.count).reduce(0, +))")
                }
                .monospacedDigit()
            }
            ForEach(months) { month in
                Section {
                    ForEach(month.sessions) { row($0) }
                } header: {
                    HStack {
                        Text(month.month.formatted(.dateTime.month(.wide).year()))
                        Spacer()
                        Text(GameStats.durationText(month.minutes)).monospacedDigit()
                    }
                    .textCase(nil)
                }
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            if loaded && months.isEmpty {
                ContentUnavailableView {
                    Label("No Sessions", systemImage: "timer")
                } description: {
                    Text("Log how long you played to see it here.")
                } actions: {
                    Button("Log Session") { logging = true }
                        .buttonStyle(.bordered)
                        .tint(GamesPalette.accent)
                }
            }
        }
        .navigationTitle("Play Time")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: env.games.activityRevision) {
            months = GameStats.sessionMonths(await env.games.activity(for: gameId), calendar: env.games.calendar)
            loaded = true
        }
        .sheet(isPresented: $logging) { LogSessionSheet(title: title, gameId: gameId) }
        .sheet(item: $editing) { LogSessionSheet(title: title, gameId: gameId, editing: $0) }
        .confirmationDialog("Delete this session?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { session in
            Button("Delete Session", role: .destructive) { env.games.deleteSession(session.id) }
        } message: { session in
            Text("\(GameStats.durationText(GameStats.minutes(session))) on \(session.at.formatted(date: .long, time: .shortened)). It leaves your stats and streaks too.")
        }
    }

    private func row(_ session: ActivityEvent) -> some View {
        GameSessionRow(session: session)
            .swipeActions(edge: .trailing) {
                // No destructive role: the row would leave before the question is answered.
                Button { deleting = session } label: { Label("Delete", systemImage: "trash") }
                    .tint(.red)
                Button { editing = session } label: { Label("Edit", systemImage: "pencil") }
                    .tint(.blue)
            }
            .contextMenu {
                Button { editing = session } label: { Label("Edit", systemImage: "pencil") }
                Button(role: .destructive) { deleting = session } label: { Label("Delete", systemImage: "trash") }
            }
    }
}

struct GameActivityRow: View {
    let event: ActivityEvent

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: GameActivityText.symbol(event.kind)).foregroundStyle(GamesPalette.accent).frame(width: 22)
            Text(GameActivityText.line(event))
            Spacer()
            Text(event.at.formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundStyle(.secondary)
        }
        .font(.subheadline)
    }
}

/// Everything logged for a game, newest first.
struct GameActivityView: View {
    let gameId: String
    @Environment(AppEnvironment.self) private var env
    @State private var events: [ActivityEvent] = []

    var body: some View {
        List(events) { GameActivityRow(event: $0) }
            .listStyle(.insetGrouped)
            .navigationTitle("Activity")
            .navigationBarTitleDisplayMode(.inline)
            .task(id: GameActivityKey(ts: env.games.game(gameId)?.ts, revision: env.games.activityRevision)) {
                events = await env.games.activity(for: gameId)
            }
    }
}

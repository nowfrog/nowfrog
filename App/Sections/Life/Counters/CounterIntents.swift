import AppIntents
import Foundation
import NowfrogCore

/// A counter as Siri and Shortcuts see it.
struct CounterEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Counter" }
    static var defaultQuery: CounterQuery { CounterQuery() }

    let id: UUID
    let name: String

    init(_ counter: Counter) {
        id = counter.id
        name = counter.name
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }
}

struct CounterQuery: EntityStringQuery {
    func entities(for identifiers: [CounterEntity.ID]) async throws -> [CounterEntity] {
        let all = await LifeStores.shared.counters.all()
        return all.filter { identifiers.contains($0.id) }.map { CounterEntity($0) }
    }

    func entities(matching string: String) async throws -> [CounterEntity] {
        let all = await LifeStores.shared.counters.all()
        return all.filter { !$0.archived && $0.name.localizedCaseInsensitiveContains(string) }.map { CounterEntity($0) }
    }

    func suggestedEntities() async throws -> [CounterEntity] {
        let all = await LifeStores.shared.counters.all()
        return all.filter { !$0.archived }.map { CounterEntity($0) }
    }
}

/// "+1" from Siri, Shortcuts, the Action button and (later) widgets and Control Center.
struct IncrementCounterIntent: AppIntent {
    static var title: LocalizedStringResource { "Add One to Counter" }

    @Parameter(title: "Counter")
    var counter: CounterEntity

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let updated = try await LifeStores.shared.counters.add(1, to: counter.id)
        let today = CounterStats.today(updated.events, now: Date(), calendar: Calendar.autoupdatingCurrent)
        return .result(dialog: "\(updated.name): \(today) today.")
    }
}

struct NowfrogShortcuts: AppShortcutsProvider {
    @AppShortcutsBuilder
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: IncrementCounterIntent(),
            phrases: [
                "Add one to \(\.$counter) in \(.applicationName)",
                "Count \(\.$counter) in \(.applicationName)",
            ],
            shortTitle: "Add One",
            systemImageName: "plus.circle"
        )
        AppShortcut(
            intent: RecordVoiceMemoIntent(),
            phrases: [
                "Record a voice memo in \(.applicationName)",
                "New voice memo in \(.applicationName)",
            ],
            shortTitle: "Record Voice Memo",
            systemImageName: "mic.fill"
        )
    }
}

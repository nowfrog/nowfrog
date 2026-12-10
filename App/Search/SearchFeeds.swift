import Foundation
import NowfrogCore

/// The sections whose models do not fill the global search themselves: the Life lists (reminders, counters,
/// subscriptions, calendar events), re-indexed on every change of their stores, and Presence's platforms.
@MainActor
enum SearchFeeds {
    static func start(_ env: AppEnvironment) {
        let search = env.search
        let reminders = env.reminders.store
        let counters = env.counters.store
        let subscriptions = env.subscriptions.store
        let calendar = env.calendar.store
        Task {
            for await s in await reminders.changes() {
                await search.replace(section: .reminders, items: LifeSearch.reminders(s))
            }
        }
        Task {
            for await list in await counters.changes() {
                await search.replace(section: .counters, items: LifeSearch.counters(list))
            }
        }
        Task {
            for await list in await subscriptions.changes() {
                await search.replace(section: .subscriptions, items: LifeSearch.subscriptions(list))
            }
        }
        Task {
            for await s in await calendar.changes() {
                await search.replace(section: .calendar, items: LifeSearch.events(s))
            }
        }
        Task { await search.replace(section: .presence, items: PresenceSearch.items()) }
    }
}

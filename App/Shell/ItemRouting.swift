import SwiftUI
import NowfrogCore

/// Opens one item (`ItemRoute`): pushed on the current tab's stack (`ShellRoute.item`) or, for what its section shows
/// as a sheet (a reminder, a subscription, a book, an event), presented as that same sheet. Without a route the
/// label opens the section, as a card header does.
struct ItemLink<Label: View>: View {
    let route: ItemRoute?
    var fallback: AppSection?
    @ViewBuilder let label: Label
    @State private var presented = false

    var body: some View {
        if let route, !route.isPrivate {
            if route.opensAsSheet {
                Button { presented = true } label: { label.contentShape(.rect) }
                    .buttonStyle(.plain)
                    .sheet(isPresented: $presented) { ItemSheet(route: route) }
            } else {
                NavigationLink(value: ShellRoute.item(route)) { label.contentShape(.rect) }
                    .buttonStyle(.plain)
            }
        } else if let section = fallback ?? route?.section {
            NavigationLink(value: ShellRoute.section(section)) { label.contentShape(.rect) }
                .buttonStyle(.plain)
        } else {
            label
        }
    }
}

/// A pushed item: the very screen its section pushes. An item that is gone (deleted since) shows its section.
struct ItemScreen: View {
    let route: ItemRoute
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        if route.isPrivate {
            // The Diary is never opened from a link without its lock: its section screen is gated.
            SectionScreen(section: route.section)
        } else {
            detail
        }
    }

    @ViewBuilder private var detail: some View {
        switch route.section {
        case .movies:
            if let id = route.intID {
                MovieDetailView(route: MovieRoute(id: id, list: route.context ?? ""))
            } else {
                SectionScreen(section: .movies)
            }
        case .tvShows:
            TVShowDetailView(id: ShowID(key: route.id))
        case .games:
            GameDetailView(gameId: route.id)
        case .shop:
            if let id = route.intID { ShopItemView(itemId: id) } else { SectionScreen(section: .shop) }
        case .counters:
            if let id = route.uuid { CounterDetailView(counterID: id) } else { SectionScreen(section: .counters) }
        case .voiceMemos:
            if let id = route.uuid { VoiceMemoDetailView(memoID: id) } else { SectionScreen(section: .voiceMemos) }
        case .rss:
            RSSReaderView(articleID: route.id, siblings: [route.id])
        case .presence:
            if let p = PresencePlatform(rawValue: route.id) {
                PresencePlatformView(platform: p)
            } else {
                SectionScreen(section: .presence)
            }
        case .social:
            SocialPostScreen(ref: route.id)
        case .saved:
            SavedItemView(itemID: route.id)
        default:
            if route.opensAsSheet {
                // A sheet item reached by a pushed link (books, reminders, subscriptions, events): shown in place.
                ItemSheet(route: route)
            } else {
                SectionScreen(section: route.section)
            }
        }
    }
}

/// A Queue post outside the Queue: the detail needs a live `SocialModel`, started here.
private struct SocialPostScreen: View {
    let ref: String
    @Environment(AppEnvironment.self) private var env
    @State private var model = SocialModel()

    var body: some View {
        SocialDraftDetailView(model: model, ref: ref)
            .task { await model.start(env) }
            .onDisappear { model.stop() }
    }
}

/// The sheet an item opens with: the same one its section presents.
struct ItemSheet: View {
    let route: ItemRoute
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        switch route.section {
        case .books:
            BookDetailView(bookId: route.id)
                .presentationDetents([.large]) // half height hid the whole book under the cover
                .presentationDragIndicator(.visible)
        case .reminders:
            if let r = env.reminders.reminders.first(where: { $0.id == route.uuid }) {
                ReminderDetailSheet(reminder: r, isNew: false)
            } else {
                gone("Reminder Deleted", "checklist")
            }
        case .subscriptions:
            if let s = env.subscriptions.subscriptions.first(where: { $0.id == route.uuid }) {
                SubscriptionEditor(target: .edit(s))
            } else {
                gone("Subscription Deleted", "creditcard")
            }
        case .calendar:
            if let o = occurrence {
                NavigationStack { EventDetailView(occurrence: o) }
            } else {
                gone("Event Deleted", "calendar")
            }
        default:
            NavigationStack { ItemScreen(route: route) }
        }
    }

    /// The occurrence starting at the route's moment, else the series' nearest one that day.
    private var occurrence: EventOccurrence? {
        guard let id = route.uuid else { return nil }
        let start = route.contextDate ?? Date()
        let around = env.calendar.occurrences(from: start.addingTimeInterval(-86_400), to: start.addingTimeInterval(86_400))
            .filter { $0.event.id == id }
        return around.first { abs($0.start.timeIntervalSince(start)) < 1 }
            ?? around.min { abs($0.start.timeIntervalSince(start)) < abs($1.start.timeIntervalSince(start)) }
    }

    private func gone(_ title: String, _ symbol: String) -> some View {
        ContentUnavailableView(title, systemImage: symbol)
            .presentationDetents([.medium])
    }
}

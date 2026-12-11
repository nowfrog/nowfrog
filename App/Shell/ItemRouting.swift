import SwiftUI
import NowfrogCore

/// Opens one item (`ItemRoute`) the way its section does (`ItemRoute.presentation`): pushed on the current tab's stack
/// (`ShellRoute.item`), as that section's sheet (a reminder, a subscription, a book, an event), or full screen
/// (SmileAI's viewer). Without a route the label opens the section, as a card header does.
struct ItemLink<Label: View>: View {
    let route: ItemRoute?
    var fallback: AppSection?
    /// Search lists Diary hits only while the Diary is unlocked: those open their item, behind the Diary lock.
    /// Everywhere else (Today) a Diary item only ever opens its locked section.
    var allowsDiary = false
    @ViewBuilder let label: Label
    @State private var presented = false

    var body: some View {
        if let route, route.kind != nil, !route.isPrivate || allowsDiary {
            switch route.presentation {
            case .sheet:
                Button { presented = true } label: { label.contentShape(.rect) }
                    .buttonStyle(.plain)
                    .sheet(isPresented: $presented) { ItemSheet(route: route) }
            case .fullScreen:
                Button { presented = true } label: { label.contentShape(.rect) }
                    .buttonStyle(.plain)
                    .fullScreenCover(isPresented: $presented) { ItemFullScreen(route: route) }
            case .push:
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
        if route.section == .journal {
            // The Journal is never opened from a link: its section screen, behind its lock.
            SectionScreen(section: .journal)
        } else if route.isPrivate {
            // ExploreIT and SmileAI items (only from Search while the Diary is unlocked): still behind the lock.
            BiometricGate { diaryDetail }
        } else {
            detail
        }
    }

    @ViewBuilder private var diaryDetail: some View {
        switch route.kind {
        case .exploreTag:
            ExploreTagView(tag: route.id)
        case .explorePhoto:
            // The photo opens in its first tag's page, the viewer already on it (as the Tags page does).
            if let tag = env.exploreit.photo(route.id)?.tags.first {
                ExploreTagView(tag: tag, openPhoto: route.id)
            } else {
                SectionScreen(section: .exploreit)
            }
        case .smileMedia:
            SmileItemViewer(key: route.id)
        default:
            SectionScreen(section: route.section)
        }
    }

    @ViewBuilder private var detail: some View {
        switch route.kind {
        case .movie:
            if let id = route.intID {
                MovieDetailView(route: MovieRoute(id: id, list: route.context ?? ""))
            } else {
                SectionScreen(section: .movies)
            }
        case .tvShow:
            TVShowDetailView(id: ShowID(key: route.id))
        case .tvEpisode:
            TVShowDetailView(id: ShowID(key: route.id), episode: route.context.flatMap(EpisodeKey.init))
        case .game:
            GameDetailView(gameId: route.id)
        case .shopItem:
            if let id = route.intID { ShopItemView(itemId: id) } else { SectionScreen(section: .shop) }
        case .counter:
            if let id = route.uuid { CounterDetailView(counterID: id) } else { SectionScreen(section: .counters) }
        case .voiceMemo:
            if let id = route.uuid { VoiceMemoDetailView(memoID: id) } else { SectionScreen(section: .voiceMemos) }
        case .note:
            // The editor asks for Face ID itself when the note is locked.
            if let id = route.uuid, env.notes.note(id) != nil { NoteEditorView(noteID: id) } else { SectionScreen(section: .notes) }
        case .rssArticle:
            RSSReaderView(articleID: route.id, siblings: [route.id])
        case .rssFeed:
            RSSArticleListView(scope: .feed(route.id))
                .navigationDestination(for: RSSRoute.self) { r in
                    switch r {
                    case .list(let scope): RSSArticleListView(scope: scope)
                    case .article(let id, let siblings): RSSReaderView(articleID: id, siblings: siblings)
                    }
                }
        case .wardrobeItem, .wardrobeLook:
            wardrobe
        case .financeAccount:
            if let id = route.uuid { FinanceAccountView(accountId: id) } else { SectionScreen(section: .finance) }
        case .presencePlatform:
            if let p = PresencePlatform(rawValue: route.id) {
                PresencePlatformView(platform: p)
            } else {
                SectionScreen(section: .presence)
            }
        case .socialPost:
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

    /// A wardrobe item or look, with the links between them (an item's looks, a look's pieces) working here too.
    @ViewBuilder private var wardrobe: some View {
        if let id = route.uuid {
            Group {
                if route.kind == .wardrobeLook { WardrobeLookDetailView(lookID: id) } else { WardrobeItemDetailView(itemID: id) }
            }
            .navigationDestination(for: WardrobeRoute.self) { r in
                switch r {
                case .item(let id): WardrobeItemDetailView(itemID: id)
                case .look(let id): WardrobeLookDetailView(lookID: id)
                }
            }
        } else {
            SectionScreen(section: .wardrobe)
        }
    }
}

/// A SmileAI item outside the gallery: the gallery's own viewer, on that item (siblings: the gallery as filtered).
private struct SmileItemViewer: View {
    let key: String
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let model = env.smileai
        if let m = model.item(key) {
            let gallery = model.gallery
            SmileViewer(items: gallery.contains { $0.key == key } ? gallery : [m], start: key)
        } else {
            ContentUnavailableView("Item Deleted", systemImage: "photo")
        }
    }
}

/// What opens full screen (SmileAI's viewer), behind the Diary lock when it is a Diary item.
struct ItemFullScreen: View {
    let route: ItemRoute

    var body: some View {
        if route.isPrivate {
            BiometricGate { content }
        } else {
            content
        }
    }

    @ViewBuilder private var content: some View {
        if route.kind == .smileMedia {
            SmileItemViewer(key: route.id)
        } else {
            NavigationStack { ItemScreen(route: route).shellDestinations() }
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
        case .finance:
            financeSheet
        case .calendar:
            if let o = occurrence {
                NavigationStack { EventDetailView(occurrence: o) }
            } else {
                gone("Event Deleted", "calendar")
            }
        default:
            NavigationStack { ItemScreen(route: route).shellDestinations() }
        }
    }

    /// A holding or a transaction: Finance's own editor sheets; an account is pushed, so it gets a stack here.
    @ViewBuilder private var financeSheet: some View {
        let snapshot = env.finance.snapshot
        switch route.kind {
        case .financeHolding:
            if let h = snapshot.file.holdings.first(where: { $0.id == route.uuid }) {
                FinanceSheetView(sheet: .editHolding(h))
            } else {
                gone("Holding Deleted", "chart.line.uptrend.xyaxis")
            }
        case .financeTransaction:
            if let t = snapshot.transactions.first(where: { $0.id == route.uuid }) {
                FinanceSheetView(sheet: .editTransaction(t))
            } else {
                gone("Transaction Deleted", "list.bullet.rectangle")
            }
        default:
            NavigationStack { ItemScreen(route: route).shellDestinations() }
        }
    }

    /// The occurrence starting at the route's moment, else the series' nearest one that day. Without a moment (a
    /// search hit): the event's next occurrence, else its last one.
    private var occurrence: EventOccurrence? {
        guard let id = route.uuid else { return nil }
        guard let start = route.contextDate else {
            return env.calendar.events.first { $0.id == id }.flatMap {
                CalendarQueries.representativeOccurrence(of: $0, now: Date(), calendar: env.calendar.calendar)
            }
        }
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

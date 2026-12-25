import SwiftUI
import NowfrogCore

enum RootTab: Hashable {
    case today, library, diary, social, life, search
}

struct SectionEntry: Identifiable {
    let id: AppSection
    let title: String
    let subtitle: String
    let tint: [Color]
    let tab: RootTab
    let destination: @MainActor () -> AnyView
}

/// Every section of the app, where it lives and what it opens. Each phase swaps its placeholder for the real screen.
enum SectionRegistry {
    @MainActor static var entries: [SectionEntry] {
        [
            // Library (mockup colours)
            make(.music, "Music", "Spotifrog", 0xff5f6d, 0x7a1fa2, .library),
            make(.movies, "Movies", "NowMovies", 0xe0533f, 0x6b1a10, .library),
            make(.tvShows, "TV Shows", "TVfrog", 0x3d7bff, 0x122a6e, .library),
            make(.books, "Books", "BookFrog", 0xf2a23a, 0x7a4a06, .library),
            make(.games, "Games", "HalfFrog", 0x34c759, 0x0e4a25, .library),
            make(.shop, "Shop", "FrogShop", 0x8e5cf0, 0x33166e, .library),
            make(.wardrobe, "Wardrobe", "Items · Looks", 0xff6fae, 0x7a1747, .library),
            make(.saved, "Saved", "Read later · Offline", 0x2ec4b6, 0x0b4f4a, .library),
            make(.photos, "Photos", "Archive · People · Albums", 0xffd166, 0xd1495b, .library),
            make(.atlas, "Atlas", "Places from your photos", 0x5fd068, 0x1d5f9e, .library),
            // Diary
            make(.journal, "Journal", "Entries", 0x6fb6ff, 0x1b4f8a, .diary),
            make(.exploreit, "ExploreIT", "Photos", 0xffb347, 0xc2541a, .diary),
            make(.smileai, "SmileAI", "Gallery · Shorts", 0xa77bff, 0x3d1d66, .diary),
            // Social
            make(.social, "Queue", "BufferBuddy", 0x0a66c2, 0x06325f, .social),
            make(.presence, "Presence", "Profiles", 0xc13584, 0x5a1640, .social),
            make(.rss, "RSS", "Feeds", 0xff9f0a, 0x7a3d00, .social),
            // Life
            make(.reminders, "Reminders", "Lists", 0x3d7bff, 0x122a6e, .life),
            make(.calendar, "Calendar", "Month · Week · Day", 0xff453a, 0x7a1010, .life),
            make(.finance, "Finance", "Accounts", 0x34c759, 0x0e4a25, .life),
            make(.inventory, "Inventory", "Objects · Places", 0xc69c6d, 0x5a3a1a, .life),
            make(.subscriptions, "Subscriptions", "Renewals", 0xff9f0a, 0x7a3d00, .life),
            make(.voiceMemos, "Voice Memos", "Recordings", 0xff453a, 0x6b0f0a, .life),
            make(.counters, "Counters", "Tap +1", 0x5e5ce6, 0x1d1b6e, .life),
            make(.notes, "Notes", "Folders", 0xffcc00, 0x8a5a00, .life),
        ]
    }

    @MainActor static func entry(_ section: AppSection) -> SectionEntry {
        entries.first { $0.id == section }!
    }

    @MainActor static func entries(in tab: RootTab) -> [SectionEntry] {
        entries.filter { $0.tab == tab }
    }

    @MainActor private static func make(_ id: AppSection, _ title: String, _ subtitle: String,
                                        _ from: UInt32, _ to: UInt32, _ tab: RootTab) -> SectionEntry {
        SectionEntry(id: id, title: title, subtitle: subtitle, tint: [Color(hex: from), Color(hex: to)], tab: tab,
                     destination: { gated(tab, screen(id)) })
    }

    /// The sections that have their real screen; the others still show the placeholder.
    @MainActor private static func screen(_ id: AppSection) -> AnyView {
        switch id {
        case .counters: return AnyView(CountersView())
        case .reminders: return AnyView(RemindersView())
        case .calendar: return AnyView(CalendarView())
        case .subscriptions: return AnyView(SubscriptionsView())
        case .finance: return AnyView(FinanceView())
        case .books: return AnyView(BooksView())
        case .movies: return AnyView(MoviesView())
        case .games: return AnyView(GamesView())
        case .shop: return AnyView(ShopView())
        case .tvShows: return AnyView(TVShowsView())
        case .social: return AnyView(SocialQueueView())
        case .presence: return AnyView(PresenceView())
        case .rss: return AnyView(RSSView())
        case .exploreit: return AnyView(ExploreITView())
        case .smileai: return AnyView(SmileAIView())
        case .journal: return AnyView(JournalView())
        case .voiceMemos: return AnyView(VoiceMemosView())
        case .notes: return AnyView(NotesView())
        case .wardrobe: return AnyView(WardrobeView())
        case .saved: return AnyView(SavedView())
        case .photos: return AnyView(PhotosView())
        case .atlas: return AnyView(AtlasView())
        case .inventory: return AnyView(InventoryView())
        default: return AnyView(SectionPlaceholderView(section: id))
        }
    }

    /// Diary screens always sit behind the lock, wherever they are opened from (tab, search, links).
    @MainActor static func gated(_ tab: RootTab, _ view: AnyView) -> AnyView {
        tab == .diary ? AnyView(BiometricGate { view }) : view
    }
}

struct SectionPlaceholderView: View {
    let section: AppSection

    var body: some View {
        let entry = SectionRegistry.entry(section)
        ContentUnavailableView {
            Label(entry.title, systemImage: "hammer")
        } description: {
            Text("Arrives in a later phase.")
        }
    }
}

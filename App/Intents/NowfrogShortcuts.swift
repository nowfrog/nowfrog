import AppIntents
import CoreSpotlight
import Foundation
import NowfrogCore

/// The Siri phrases (an app gets ten App Shortcuts; every other intent is in the Shortcuts app, Spotlight's actions and
/// Apple Intelligence without a phrase of its own). "nowfrog" must be in each phrase.
struct NowfrogShortcuts: AppShortcutsProvider {
    @AppShortcutsBuilder
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskNowfrogIntent(),
            phrases: [
                "What's my \(\.$topic) in \(.applicationName)",
                "How is my \(\.$topic) in \(.applicationName)",
                "Show my \(\.$topic) in \(.applicationName)",
                "Ask \(.applicationName) about my \(\.$topic)",
                "\(.applicationName) \(\.$topic)",
            ],
            shortTitle: "Ask nowfrog",
            systemImageName: "bubble.left.and.text.bubble.right"
        )
        AppShortcut(
            intent: NextEpisodeIntent(),
            phrases: [
                "What's the next episode of \(\.$show) in \(.applicationName)",
                "Next episode of \(\.$show) in \(.applicationName)",
                "What do I watch next of \(\.$show) in \(.applicationName)",
            ],
            shortTitle: "Next Episode",
            systemImageName: "play.tv"
        )
        AppShortcut(
            intent: MarkEpisodeWatchedIntent(),
            phrases: [
                "Mark \(\.$show) watched in \(.applicationName)",
                "I watched \(\.$show) in \(.applicationName)",
                "Mark the next episode of \(\.$show) watched in \(.applicationName)",
            ],
            shortTitle: "Mark Episode Watched",
            systemImageName: "checkmark.circle"
        )
        AppShortcut(
            intent: AddToWatchlistIntent(),
            phrases: [
                "Add a \(\.$kind) to my watchlist in \(.applicationName)",
                "Add to my watchlist in \(.applicationName)",
                "Add a \(\.$kind) to \(.applicationName)",
            ],
            shortTitle: "Add to Watchlist",
            systemImageName: "bookmark"
        )
        AppShortcut(
            intent: UpdateBookProgressIntent(),
            phrases: [
                "Update my page in \(\.$book) in \(.applicationName)",
                "Update \(\.$book) in \(.applicationName)",
                "Log my reading in \(.applicationName)",
            ],
            shortTitle: "Reading Progress",
            systemImageName: "book"
        )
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
        AppShortcut(
            intent: AddReminderIntent(),
            phrases: [
                "Add a reminder in \(.applicationName)",
                "Remind me in \(.applicationName)",
                "New reminder in \(.applicationName)",
            ],
            shortTitle: "Add Reminder",
            systemImageName: "checklist"
        )
        AppShortcut(
            intent: LogTransactionIntent(),
            phrases: [
                "Log an \(\.$kind) in \(.applicationName)",
                "Add an \(\.$kind) in \(.applicationName)",
                "Log a payment in \(.applicationName)",
            ],
            shortTitle: "Log Expense",
            systemImageName: "eurosign.circle"
        )
        AppShortcut(
            intent: PlayPlaylistIntent(),
            phrases: [
                "Play \(\.$playlist) in \(.applicationName)",
                "Play my \(\.$playlist) playlist in \(.applicationName)",
                "Play music in \(.applicationName)",
            ],
            shortTitle: "Play Playlist",
            systemImageName: "music.note.list"
        )
    }
}

/// Books, films and shows in Spotlight (as entities Siri and Apple Intelligence also understand), and the names the
/// Siri phrases accept (shows, books, playlists, counters). At most once an hour, when the app comes to the front.
@MainActor
enum NowfrogSpotlight {
    private static let key = "spotlight.entitiesIndexedAt"
    private static var running = false

    static func refresh(_ env: AppEnvironment, force: Bool = false) async {
        let last = UserDefaults.standard.double(forKey: key)
        guard !running, force || Date().timeIntervalSince1970 - last > 3600 else { return }
        running = true
        defer { running = false }
        let books = await IntentReads.books(env).books.map(BookEntity.init)
        let movies = IntentReads.allMovies(await IntentReads.movies(env)).map(MovieEntity.init)
        let shows = await IntentReads.tv(env).shows.values.map(ShowEntity.init)
        let index = CSSearchableIndex.default()
        do {
            try await index.deleteAppEntities(ofType: BookEntity.self)
            try await index.deleteAppEntities(ofType: MovieEntity.self)
            try await index.deleteAppEntities(ofType: ShowEntity.self)
            try await index.indexAppEntities(books)
            try await index.indexAppEntities(movies)
            try await index.indexAppEntities(Array(shows))
            await NotesSpotlight.refresh(env)
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: key)
        } catch {
            // Spotlight is best effort: the next activation tries again.
        }
        NowfrogShortcuts.updateAppShortcutParameters()
    }
}

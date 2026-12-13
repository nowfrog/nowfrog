import Foundation
import NowfrogCore

/// Writes the lists the share sheet picks from (games, notes, clothes, Shop items, books, films, shows) into the App
/// Group, so "Send to nowfrog" can ask "which game?" without the app running. Written when the app goes to the
/// background and after the share intake ran. Locked notes are never in it, the Journal has no list.
@MainActor
enum ShareCatalogWriter {
    /// The catalog from the sections' current state (also the in-app picker's source).
    static func build(_ env: AppEnvironment) -> ShareCatalog {
        var c = ShareCatalog(updatedAt: Date())
        c.set(.games, ShareCatalogBuilder.games(env.games.games))
        c.set(.notes, ShareCatalogBuilder.notes(env.notes.snapshot.notes))
        c.set(.wardrobe, ShareCatalogBuilder.wardrobe(env.wardrobe.snapshot.items))
        c.set(.shop, ShareCatalogBuilder.shop(Array(env.shop.catalog.snapshot.items.values)))
        c.set(.books, ShareCatalogBuilder.books(env.books.library.books))
        c.set(.movies, ShareCatalogBuilder.movies(env.movies.catalog))
        c.set(.tvShows, ShareCatalogBuilder.tvShows(Array(env.tvShows.doc.shows.values)))
        return c
    }

    /// A list that has not loaded yet (a section still starting) keeps what the last write had.
    static func write(_ env: AppEnvironment) {
        guard let dir = ShareContainer.groupURL() else { return }
        var next = build(env)
        if let previous = ShareCatalog.load(from: dir) {
            for d in ShareDestination.allCases where next.entries(d).isEmpty && !previous.entries(d).isEmpty && !loaded(d, env) {
                next.set(d, previous.entries(d))
            }
        }
        let catalog = next
        Task.detached(priority: .utility) { try? catalog.write(to: dir) }
    }

    private static func loaded(_ d: ShareDestination, _ env: AppEnvironment) -> Bool {
        switch d {
        case .games: return env.games.loaded
        case .movies: return env.movies.loaded
        default: return false
        }
    }
}

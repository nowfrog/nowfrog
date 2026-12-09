import SwiftUI
import NowfrogCore

/// Movies › Settings: the list Movies shows when it opens ("Open On"), kept on this device with the section's other
/// preferences (`movies.*` in UserDefaults).
struct MoviesSettingsSheet: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @AppStorage(MovieStartList.storageKey) private var startRaw = MovieStartList.lastOpened.rawValue

    var body: some View {
        let catalog = env.movies.catalog
        let choice = MovieStartList(rawValue: startRaw) ?? .lastOpened
        // a saved list missing from the loaded lists (deleted here or on the web)
        let gone = !catalog.isEmpty && !catalog.isAvailable(choice)
        NavigationStack {
            Form {
                Section {
                    Picker("Open On", selection: $startRaw) {
                        Text("Last Opened List").tag(MovieStartList.lastOpened.rawValue)
                        Text("Newest Watched Year").tag(MovieStartList.newestWatched.rawValue)
                        // the saved list, even if it is gone, so the picker always shows what is stored
                        if gone, case .list(let slug) = choice {
                            Text("\(MovieList.humanize(slug)) (removed)").tag(startRaw)
                        }
                        ForEach(Self.lists(catalog)) { l in
                            Text(l.displayName).tag(MovieStartList.list(l.slug).rawValue)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("Open On")
                } footer: {
                    Text(footer(choice, gone: gone))
                }
            }
            .navigationTitle("Movies Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    /// The web app's order: Favourites, Watchlist, the Watched years (newest first), the Collections.
    private static func lists(_ c: MovieCatalog) -> [MovieList] {
        var out: [MovieList] = [c.favourites, c.watchlist].compactMap { $0 }
        out.append(contentsOf: c.watchedLists.reversed())
        out.append(contentsOf: c.collections)
        return out
    }

    private func footer(_ choice: MovieStartList, gone: Bool) -> String {
        if gone {
            return "That list no longer exists: Movies opens on the last list you viewed until you choose another."
        }
        switch choice {
        case .lastOpened: return "Movies opens where you left it."
        case .newestWatched: return "Movies opens on the most recent Watched year, and moves to a new year by itself."
        case .list: return "Movies always opens on this list. If it is deleted, Movies opens on the last list you viewed."
        }
    }
}

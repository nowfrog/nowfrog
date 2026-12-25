import AppIntents
import SwiftUI
import NowfrogCore

// Siri, Shortcuts, Spotlight, the Action button and Apple Intelligence reach nowfrog through the App Intents in this
// folder. They call the same models and stores as the screens (registered once with `AppDependencyManager` in
// `NowfrogApp.init`); the spoken answers and the name matching are in NowfrogCore (`AssistantSpeech`,
// `AssistantMatch`, `AssistantRoutes`). The Diary (Journal, ExploreIT, SmileAI) is never exposed here.

/// A failure Siri reads out as it is.
struct NowfrogIntentError: Error, CustomLocalizedStringResourceConvertible {
    let message: String
    init(_ message: String) { self.message = message }
    var localizedStringResource: LocalizedStringResource { "\(message)" }
}

/// What an intent asked the app to show: an item (its detail, as Today's rows open it) or a section.
@MainActor @Observable
final class IntentRouter {
    static let shared = IntentRouter()

    enum Target: Identifiable, Equatable {
        case item(ItemRoute)
        case section(AppSection)

        var id: String {
            switch self {
            case .item(let r): return r.string
            case .section(let s): return "section:\(s.rawValue)"
            }
        }
    }

    var target: Target?

    func open(_ route: ItemRoute) {
        guard !route.isPrivate, AssistantRoutes.exposes(route.section) else { return }
        target = .item(route)
    }

    func open(_ section: AppSection) {
        guard AssistantRoutes.exposes(section) else { return }
        target = .section(section)
    }

    /// A `nowfrog://` link: any item or section, Finance included (a reminder can link a holding). Diary items and
    /// sections open behind the Diary lock, as everywhere (`ItemScreen`, the Diary sections' own lock).
    func open(_ link: OpenLink) {
        target = nil
        switch link {
        case .item(let route): target = .item(route)
        case .section(let section): target = .section(section)
        }
    }
}

private struct IntentRoutesPresenter: ViewModifier {
    @Environment(AppEnvironment.self) private var env

    func body(content: Content) -> some View {
        @Bindable var router = IntentRouter.shared
        content
            .sheet(item: $router.target) { target in
                switch target {
                case .item(let route):
                    ItemSheet(route: route).environment(env)
                case .section(let section):
                    NavigationStack {
                        SectionScreen(section: section)
                            .shellDestinations()
                    }
                    .environment(env)
                }
            }
            // nowfrog://open/<section>[/<id>] (reminder links, widgets, Shortcuts "Open URL", Safari); the scheme is
            // registered in project.yml (CFBundleURLTypes).
            .onOpenURL { url in
                guard let link = OpenLink(url: url) else { return }
                // Music is its own full-screen world, not a sheet (the widgets' music shelf links here)
                if link == .section(.music) {
                    router.target = nil
                    env.openMusic()
                } else if case .item(let route) = link, route.section == .music {
                    // a music page (a playlist, an album, a mix): Music opens on it. Navigation only: any page or app
                    // can open a nowfrog:// link, so playback starts only from the widgets' App Intents
                    router.target = nil
                    WidgetMusicPlayback.navigate(route.id, env: env)
                } else {
                    router.open(link)
                }
            }
    }
}

extension View {
    /// The sheet that shows what Siri, Shortcuts or Spotlight opened, and the nowfrog:// links. Once, at the root.
    func intentRoutes() -> some View { modifier(IntentRoutesPresenter()) }
}

/// Reads for the intents: the stores' current state, waiting for the first value of their change streams.
@MainActor
enum IntentReads {
    static func first<T: Sendable>(_ stream: AsyncStream<T>) async -> T? {
        for await value in stream { return value }
        return nil
    }

    static func books(_ env: AppEnvironment) async -> BookLibrary {
        let store = env.books.store
        await store.load()
        return await first(await store.changes()) ?? BookLibrary()
    }

    static func movies(_ env: AppEnvironment) async -> MovieCatalog {
        let store = env.movies.store
        return await first(await store.changes()) ?? MovieCatalog()
    }

    static func tv(_ env: AppEnvironment) async -> TVDocument {
        await env.tvShows.library.current()
    }

    /// One copy of every film in the lists (the fullest), sorted by title.
    nonisolated static func allMovies(_ catalog: MovieCatalog) -> [Movie] {
        var seen = Set<Int>()
        var out: [Movie] = []
        for l in catalog.lists {
            for m in catalog.movies(in: l.slug) where seen.insert(m.id).inserted {
                out.append(catalog.record(m.id) ?? m)
            }
        }
        return out.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    nonisolated static func year(_ date: String?) -> String {
        guard let date, date.count >= 4 else { return "" }
        return String(date.prefix(4))
    }
}

extension AppEnvironment {
    /// The models running as after a normal launch (an intent can start the app in the background, without a scene).
    func readyForIntents() async {
        await start()
    }
}

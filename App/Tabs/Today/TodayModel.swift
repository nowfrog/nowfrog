import SwiftUI
import NowfrogCore

/// What Today needs beyond the sections' own models: the card arrangement (Documents/Profile/today.json), the recent
/// activity read from every section's log, the Social queue, the top unread articles, the login states and the
/// Music card's cached snapshot. Everything here reads files on the phone, off the main thread; nothing calls a server.
@MainActor @Observable
final class TodayModel {
    private(set) var preferences: TodayPreferences
    /// Events of the last week from every section's `activity.jsonl` (never the Diary's).
    private(set) var recentActivity: [ActivityEvent] = []
    private(set) var socialDrafts: [SocialDraft] = []
    private(set) var rssTop: [RSSRow] = []
    private(set) var loggedIn: [ServiceID: Bool] = [:]
    private(set) var music: TodayMusicSnapshot?
    var errorMessage: String?

    @ObservationIgnored let store: TodayPreferencesStore
    @ObservationIgnored private let folders: LocalFolders
    @ObservationIgnored private let musicCache: JSONFileStore
    @ObservationIgnored private var activityLoadedAt: Date?
    @ObservationIgnored private var activityTask: Task<Void, Never>?
    @ObservationIgnored private var socialTask: Task<Void, Never>?
    @ObservationIgnored private var rssRevision = -1
    @ObservationIgnored private var started = false

    static let musicCacheName = "today-music"
    /// The folders whose activity Today counts. The Diary (Journal, ExploreIT, SmileAI) is never read.
    static let activityFolders: [UserFolder] = [.reminders, .calendar, .subscriptions, .counters, .books, .movies, .games,
                                                .shop, .tvShows, .social, .presence, .rss, .voiceMemos, .notes]

    init(folders: LocalFolders) {
        let prefs = TodayPreferencesStore(folders: folders)
        let cache = JSONFileStore(directory: folders.stateDirectory)
        self.folders = folders
        store = prefs
        musicCache = cache
        // Tiny files: read at once so Today's first frame already has its order and the Music card.
        preferences = (try? prefs.load()) ?? TodayPreferences()
        music = (try? cache.read(TodayMusicSnapshot.self, name: "today-music")) ?? nil
    }

    // MARK: Lifecycle

    /// Called when Today appears: refreshes what is older than a minute. Cheap when nothing changed.
    func appeared(_ env: AppEnvironment) {
        if !started {
            started = true
            listenToSocial()
        }
        reloadPreferences()
        if activityLoadedAt.map({ Date().timeIntervalSince($0) > 60 }) ?? true { reloadActivity() }
        Task { [weak self] in
            await self?.refreshLogins(env)
            await self?.refreshRSS(env)
            await self?.refreshMusic(env)
        }
    }

    /// Pull to refresh: everything again, after the sections synced.
    func refresh(_ env: AppEnvironment) async {
        reloadActivity()
        rssRevision = -1
        await refreshLogins(env)
        await refreshRSS(env)
        await refreshMusic(env)
    }

    // MARK: Preferences

    func reloadPreferences() {
        if let loaded = try? store.load(), loaded != preferences { preferences = loaded }
    }

    func update(_ change: (inout TodayPreferences) -> Void) {
        var p = preferences
        change(&p)
        guard p != preferences else { return }
        preferences = p
        do { try store.save(p) } catch { errorMessage = error.localizedDescription }
    }

    // MARK: Activity

    func reloadActivity() {
        activityTask?.cancel()
        let dirs = Self.activityFolders.map { folders.url($0) }
        activityTask = Task { [weak self] in
            let events = await Task.detached(priority: .utility) { () -> [ActivityEvent] in
                let now = Date()
                var all: [ActivityEvent] = []
                for dir in dirs {
                    let read = (try? ActivityLog(directory: dir).read().events) ?? []
                    all += TodayActivity.recent(read, now: now, calendar: .autoupdatingCurrent, days: 7)
                }
                return all
            }.value
            guard !Task.isCancelled, let self else { return }
            self.recentActivity = events
            self.activityLoadedAt = Date()
        }
    }

    // MARK: Social

    private func listenToSocial() {
        let store = SocialStores.shared.store
        socialTask = Task { [weak self] in
            await store.load()
            for await snapshot in await store.changes() {
                guard let self else { return }
                self.socialDrafts = snapshot.drafts
            }
        }
    }

    // MARK: RSS

    /// The three newest unread articles, reread when the RSS store changed.
    func refreshRSS(_ env: AppEnvironment) async {
        let rss = env.rss
        guard rss.revision != rssRevision else { return }
        rssRevision = rss.revision
        guard rss.totalUnread > 0 else {
            rssTop = []
            return
        }
        rssTop = Array(await rss.rows(.all, unreadOnly: true).prefix(3))
    }

    // MARK: Logins

    func refreshLogins(_ env: AppEnvironment) async {
        var out: [ServiceID: Bool] = [:]
        for id in TodayConnect.services { out[id] = await env.isLoggedIn(id) }
        if out != loggedIn { loggedIn = out }
    }

    // MARK: Music

    /// Only when the Spotifrog engine is already open (Today never opens it): recent plays and this week's Weekly
    /// Discoveries, saved so the next launch shows them at once.
    func refreshMusic(_ env: AppEnvironment) async {
        guard let library = env.music?.library else { return }
        let recent = (try? await library.recentTracks(limit: 8)) ?? []
        let weekly: GeneratedPlaylist? = (try? await library.generatedPlaylist(Weekly.id)) ?? nil
        let snapshot = TodayMusicSnapshot(recent: recent.map(TodayMusicSnapshot.Item.init),
                                          weekly: weekly.map(TodayMusicSnapshot.Weekly.init), updatedAt: Date())
        guard snapshot.recent != music?.recent || snapshot.weekly != music?.weekly else { return }
        music = snapshot
        let cache = musicCache, name = Self.musicCacheName
        Task.detached(priority: .utility) { try? cache.write(snapshot, name: name) }
    }
}

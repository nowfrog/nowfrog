import SwiftUI
import UIKit
import NowfrogCore

extension Notification.Name {
    /// A music play was written to the Spotifrog library (posted by `TimeSpentPlayStore`).
    static let timeSpentMusicSaved = Notification.Name("nowfrog.timeSpent.musicSaved")
}

/// Time spent consuming content, for the Life Clock and its Today card: every section's history turned into minutes
/// per day (NowfrogCore `TimeSpentSources`), indexed off the main actor (`TimeSpentLedger`), plus the in-app
/// measuring of the Saved video player (non-YouTube videos) and the RSS reader (`Documents/Profile/time-spent.json`),
/// the YouTube & Shorts estimate from the Google Takeout watch history (imported from Google Drive by the app,
/// `importTakeoutIfDue`; daily totals read from the Worker, `Documents/Profile/youtube-watch-time.json`). Nothing else
/// leaves the phone. The Diary, Photos and Finance are never read.
@MainActor @Observable
final class TimeSpentModel {
    private(set) var ledger: TimeSpentLedger?
    /// Moves every time `ledger` is rebuilt (the grid's heat is recomputed then).
    private(set) var revision = 0
    /// The profile's calendar (time zone), else the phone's: the same days as the Life Clock grid.
    private(set) var calendar: Calendar = .autoupdatingCurrent
    var errorMessage: String?
    /// The Worker's YouTube & Shorts daily totals (Google Takeout watch history), last fetched.
    private(set) var youtube: YouTubeDaily?
    /// The app's Google Takeout import (Application Support): zips read, views sent, the last import for Today.
    private(set) var takeoutState: YouTubeTakeoutState
    /// While an import reads zips and sends views (Today: "Importing YouTube history… 2/3 files").
    private(set) var takeoutProgress: YouTubeTakeoutImporter.Progress?
    /// Which import cards were already opened or dismissed.
    private(set) var youtubeImportSeen: YouTubeImportSeen
    /// Gives the nowfrog Worker client (nil when not logged in).
    @ObservationIgnored var api: @MainActor () async -> APIClient? = { nil }

    enum Source: CaseIterable { case tv, movies, games, books, music, tracked, youtube }

    private struct Session {
        let category: TimeSpentCategory
        /// nil while the app is in the background.
        var since: Date?
    }

    @ObservationIgnored private weak var env: AppEnvironment?
    @ObservationIgnored private var entries: [Source: [TimeSpentEntry]] = [:]
    @ObservationIgnored private var tracked: TrackedTime
    @ObservationIgnored private let trackedStore: TrackedTimeStore
    @ObservationIgnored private let cache: JSONFileStore
    @ObservationIgnored private var pending: [Source: Task<Void, Never>] = [:]
    @ObservationIgnored private var buildTask: Task<Void, Never>?
    @ObservationIgnored private var checkpointTask: Task<Void, Never>?
    @ObservationIgnored private var sessions: [UUID: Session] = [:]
    @ObservationIgnored private var started = false
    @ObservationIgnored private var musicObserver: NSObjectProtocol?
    @ObservationIgnored private let youtubeStore: YouTubeDailyStore
    @ObservationIgnored private var youtubeFetchedAt: Date?
    @ObservationIgnored private var youtubeTask: Task<Void, Never>?
    @ObservationIgnored private let takeoutStore: YouTubeTakeoutStateStore
    @ObservationIgnored private var takeoutRunning = false

    static let musicCacheName = "time-spent-music"
    static let importSeenName = "youtube-import-seen"
    /// Running sessions are written down this often, so a long video counts while it plays.
    static let checkpointInterval: Duration = .seconds(120)

    init(folders: LocalFolders) {
        let trackedStore = TrackedTimeStore(folders: folders)
        self.trackedStore = trackedStore
        let youtubeStore = YouTubeDailyStore(folders: folders)
        self.youtubeStore = youtubeStore
        let cache = JSONFileStore(directory: folders.stateDirectory)
        self.cache = cache
        tracked = (try? trackedStore.load()) ?? TrackedTime()
        youtube = try? youtubeStore.load()
        // tiny files in Application Support: Today's first frame already knows whether to show the YouTube row
        let takeoutStore = YouTubeTakeoutStateStore(directory: folders.stateDirectory)
        self.takeoutStore = takeoutStore
        takeoutState = takeoutStore.load()
        youtubeImportSeen = ((try? cache.read(YouTubeImportSeen.self, name: Self.importSeenName)) ?? nil) ?? YouTubeImportSeen()
    }

    // MARK: Lifecycle

    func start(_ env: AppEnvironment) {
        guard !started else { return }
        started = true
        self.env = env
        calendar = env.profile.profile?.calendar ?? .autoupdatingCurrent
        entries[.tracked] = TimeSpentSources.tracked(tracked, calendar: calendar)
        entries[.music] = cachedMusic()
        entries[.youtube] = youtube.map { TimeSpentSources.youtube($0, calendar: calendar) } ?? []
        watch({ env.tvShows.doc }) { $0.schedule(.tv) }
        watch({ env.movies.catalog }) { $0.schedule(.movies) }
        watch({ env.games.activityRevision }) { $0.schedule(.games) }
        watch({ env.books.library }) { $0.schedule(.books) }
        watch({ env.profile.profile?.timeZoneId }) { $0.profileChanged() }
        watch({ env.music != nil }) { $0.schedule(.music) }
        musicObserver = NotificationCenter.default.addObserver(forName: .timeSpentMusicSaved, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.schedule(.music) }
        }
        for s in [Source.tv, .movies, .games, .books, .music] { schedule(s, after: .seconds(2)) }
        rebuild()
    }

    /// The app came to the foreground: measuring resumes.
    func becameActive() {
        let now = Date()
        for id in sessions.keys where sessions[id]?.since == nil { sessions[id]?.since = now }
        schedule(.music)
        refreshYouTube()
        // the Photos Drive connection restores itself at launch: give it a moment
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            await self?.importTakeoutIfDue()
        }
    }

    /// The app went to the background: running sessions are written down and pause.
    func enteredBackground() {
        let now = Date()
        for (id, s) in sessions {
            guard let since = s.since else { continue }
            sessions[id]?.since = nil
            record(s.category, from: since, to: now)
        }
    }

    /// After a restore from the backup: the measured time is read again from Documents.
    func reloadFiles() {
        tracked = (try? trackedStore.load()) ?? TrackedTime()
        youtube = try? youtubeStore.load()
        entries[.tracked] = TimeSpentSources.tracked(tracked, calendar: calendar)
        entries[.youtube] = youtube.map { TimeSpentSources.youtube($0, calendar: calendar) } ?? []
        rebuild()
    }

    // MARK: YouTube (Google Takeout, via the Worker)

    /// Reads the Worker's daily totals again: on every sync (at most every 15 minutes) and, `force`, when the Life
    /// Clock opens (at most every minute). The last answer is kept in Documents/Profile for offline use.
    func refreshYouTube(force: Bool = false) {
        let wait: TimeInterval = force ? 60 : 15 * 60
        if let at = youtubeFetchedAt, Date().timeIntervalSince(at) < wait { return }
        guard youtubeTask == nil else { return }
        youtubeTask = Task { [weak self] in
            defer { self?.youtubeTask = nil }
            guard let self, let client = await self.api() else { return }
            let tz = self.calendar.timeZone
            guard let fresh = try? await YouTubeDailyClient.fetch(client, timeZone: tz) else { return }
            self.youtubeFetchedAt = Date()
            guard fresh != self.youtube else { return }
            self.youtube = fresh
            let store = self.youtubeStore
            Task.detached(priority: .utility) { try? store.save(fresh) }
            self.schedule(.youtube, after: .zero)
        }
    }

    // MARK: YouTube (Google Takeout on Drive, imported by the app)

    /// Reads the newest Google Takeout export's watch history from Google Drive (the Photos connection, read-only:
    /// no new consent) and sends the new views to the Worker: at most once a day (an hour after a failed try), when
    /// the app comes to the foreground and from the background refresh. Nothing happens while Drive is not connected.
    func importTakeoutIfDue(force: Bool = false) async {
        guard !takeoutRunning, force || takeoutState.isDue(now: Date()), let env,
              let drive = try? env.photos.originals.driveClient() else { return }
        takeoutRunning = true
        defer { takeoutRunning = false }
        guard let client = await api() else { return }
        // streamed, and stopped past the size the zip declares (at most 200 MB): never a runaway inflate
        let cap = Int(YouTubeTakeoutImporter.maxMember)
        let importer = YouTubeTakeoutImporter(drive: drive, api: client, inflate: { raw, expected in
            try TakeoutInflate.inflate(raw, expected: expected, cap: cap)
        })
        let store = takeoutStore, start = takeoutState
        let showProgress: @Sendable (YouTubeTakeoutImporter.Progress) async -> Void = { [weak self] p in
            await MainActor.run { self?.takeoutProgress = p }
        }
        let saved: @Sendable (YouTubeTakeoutState) async -> Void = { [weak self] s in
            store.save(s)
            await MainActor.run { self?.takeoutState = s }
        }
        // reading, inflating and parsing a history of years: off the main actor
        let result = await Task.detached(priority: .utility) { () -> YouTubeTakeoutState? in
            try? await importer.run(start, progress: showProgress, save: saved)
        }.value
        takeoutProgress = nil
        takeoutState = result ?? store.load()
        if takeoutState.lastImportAt != start.lastImportAt {
            // new views: read the daily totals again now
            youtubeFetchedAt = nil
            refreshYouTube()
        }
    }

    /// Today's YouTube row: progress while importing, new views from the last import (once), or no new export for
    /// more than 70 days.
    var youtubeImportCard: YouTubeImportCard? {
        YouTubeImportCard.make(state: takeoutState, progress: takeoutProgress, historyUpdatedAt: youtube?.updatedAt,
                               seen: youtubeImportSeen, now: Date())
    }

    /// The row was opened (Time Spent): it goes away when Today shows again (`commitOpenedYouTubeImport`), not while
    /// its link is still on the navigation stack.
    @ObservationIgnored private var openedImport: YouTubeImportCard?

    func openedYouTubeImport(_ card: YouTubeImportCard) { openedImport = card }

    func commitOpenedYouTubeImport() {
        guard let card = openedImport else { return }
        openedImport = nil
        dismissYouTubeImport(card)
    }

    func dismissYouTubeImport(_ card: YouTubeImportCard) {
        var seen = youtubeImportSeen
        seen.dismiss(card)
        guard seen != youtubeImportSeen else { return }
        youtubeImportSeen = seen
        let cache = self.cache, name = Self.importSeenName
        Task.detached(priority: .utility) { _ = try? cache.write(seen, name: name) }
    }

    // MARK: Measuring

    /// Starts measuring a screen (video playing, article open). Pair with `end`.
    func begin(_ category: TimeSpentCategory) -> UUID {
        let id = UUID()
        let active = UIApplication.shared.applicationState != .background
        sessions[id] = Session(category: category, since: active ? Date() : nil)
        startCheckpoints()
        return id
    }

    func end(_ id: UUID) {
        guard let s = sessions.removeValue(forKey: id) else { return }
        if let since = s.since { record(s.category, from: since, to: Date()) }
        if sessions.isEmpty {
            checkpointTask?.cancel()
            checkpointTask = nil
        }
    }

    private func startCheckpoints() {
        guard checkpointTask == nil else { return }
        checkpointTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.checkpointInterval)
                guard !Task.isCancelled, let self else { return }
                self.checkpoint()
            }
        }
    }

    private func checkpoint() {
        let now = Date()
        for (id, s) in sessions {
            guard let since = s.since, now.timeIntervalSince(since) >= TrackedTime.minimumSession else { continue }
            sessions[id]?.since = now
            record(s.category, from: since, to: now)
        }
    }

    private func record(_ category: TimeSpentCategory, from: Date, to: Date) {
        guard tracked.record(category, from: from, to: to, calendar: calendar) else { return }
        do { try trackedStore.save(tracked) } catch { errorMessage = error.localizedDescription }
        entries[.tracked] = TimeSpentSources.tracked(tracked, calendar: calendar)
        rebuild()
    }

    // MARK: Sources

    /// Re-runs `read` whenever what it reads changes.
    private func watch<T>(_ read: @escaping @MainActor @Sendable () -> T, _ changed: @escaping @MainActor @Sendable (TimeSpentModel) -> Void) {
        withObservationTracking {
            _ = read()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                changed(self)
                self.watch(read, changed)
            }
        }
    }

    private func profileChanged() {
        let new = env?.profile.profile?.calendar ?? .autoupdatingCurrent
        guard new.timeZone != calendar.timeZone else { return }
        calendar = new
        entries[.tracked] = TimeSpentSources.tracked(tracked, calendar: calendar)
        entries[.music] = cachedMusic()
        for s in [Source.tv, .movies, .games, .books, .music, .youtube] { schedule(s, after: .zero) }
        // the Worker's days are in the time zone asked for: ask again in the new one
        youtubeFetchedAt = nil
        refreshYouTube()
    }

    /// Changes come in bursts (a season marked, a sync): one refresh per source after a short pause.
    private func schedule(_ source: Source, after delay: Duration = .seconds(1)) {
        pending[source]?.cancel()
        pending[source] = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            await self.refresh(source)
        }
    }

    private func refresh(_ source: Source) async {
        guard let env else { return }
        let cal = calendar
        let new: [TimeSpentEntry]
        switch source {
        case .tv:
            let doc = env.tvShows.doc
            new = await Task.detached(priority: .utility) { TimeSpentSources.tv(doc, calendar: cal) }.value
        case .movies:
            let catalog = env.movies.catalog
            new = await Task.detached(priority: .utility) { TimeSpentSources.movies(catalog.watchEvents(), calendar: cal) }.value
        case .games:
            let events = await env.games.allActivity()
            new = await Task.detached(priority: .utility) { TimeSpentSources.games(events, calendar: cal) }.value
        case .books:
            let books = env.books.library.books
            new = await Task.detached(priority: .utility) { TimeSpentSources.books(books, calendar: cal) }.value
        case .music:
            // only when the Spotifrog engine is already open (as Today): the last figures are cached for next time
            guard let library = env.music?.library, let listens = try? await library.listening() else { return }
            new = await Task.detached(priority: .utility) { TimeSpentSources.music(listens, calendar: cal) }.value
            saveMusicCache(new)
        case .tracked:
            new = TimeSpentSources.tracked(tracked, calendar: cal)
        case .youtube:
            let daily = youtube
            new = await Task.detached(priority: .utility) { daily.map { TimeSpentSources.youtube($0, calendar: cal) } ?? [] }.value
        }
        guard cal.timeZone == calendar.timeZone else { return }
        entries[source] = new
        rebuild()
    }

    private func rebuild() {
        let all = Source.allCases.flatMap { entries[$0] ?? [] }
        let cal = calendar
        buildTask?.cancel()
        buildTask = Task { [weak self] in
            let built = await Task.detached(priority: .utility) { TimeSpentLedger(entries: all, calendar: cal) }.value
            guard !Task.isCancelled, let self else { return }
            self.ledger = built
            self.revision += 1
        }
    }

    // MARK: Music cache

    private func cachedMusic() -> [TimeSpentEntry] {
        let days = ((try? cache.read([String: Double].self, name: Self.musicCacheName)) ?? nil) ?? [:]
        return days.compactMap { key, minutes in
            TVDates.startOfDay(key, calendar).map { TimeSpentEntry(category: .music, day: $0, minutes: minutes) }
        }
    }

    private func saveMusicCache(_ entries: [TimeSpentEntry]) {
        var days: [String: Double] = [:]
        for e in entries {
            guard let d = e.day else { continue }
            days[TVDates.day(d, calendar), default: 0] += e.minutes
        }
        let cache = self.cache, name = Self.musicCacheName
        Task.detached(priority: .utility) { try? cache.write(days, name: name) }
    }
}

/// The Spotifrog player's play store, telling the Life Clock when a play was written.
struct TimeSpentPlayStore: PlayStore {
    let base: any PlayStore

    func startPlay(_ t: Track, startedAt: Int64, context: PlayContext?) async throws -> Int64 {
        try await base.startPlay(t, startedAt: startedAt, context: context)
    }

    func finishPlay(_ playId: Int64?, _ t: Track, _ p: Play) async throws {
        try await base.finishPlay(playId, t, p)
        await MainActor.run { NotificationCenter.default.post(name: .timeSpentMusicSaved, object: nil) }
    }
}

/// Measures the time a screen is on (and `active`) as time spent on `category`.
struct TimeSpentTracking: ViewModifier {
    let category: TimeSpentCategory
    let active: Bool
    @Environment(AppEnvironment.self) private var env
    @State private var token: UUID?

    func body(content: Content) -> some View {
        content
            .onAppear { update(active) }
            .onDisappear { update(false) }
            .onChange(of: active) { _, on in update(on) }
    }

    private func update(_ on: Bool) {
        if on, token == nil {
            token = env.timeSpent.begin(category)
        } else if !on, let t = token {
            token = nil
            env.timeSpent.end(t)
        }
    }
}

extension View {
    func tracksTimeSpent(_ category: TimeSpentCategory, while active: Bool = true) -> some View {
        modifier(TimeSpentTracking(category: category, active: active))
    }
}

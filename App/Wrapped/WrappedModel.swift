import SwiftUI
import NowfrogCore

/// nowfrog Wrapped: the yearly recap in stories (NowfrogCore `WrappedBuilder`, `WrappedTheme`, `WrappedSnapshot`).
/// Each year is saved in Documents/Wrapped/<year>.json the first time it is opened, saved again on every view until
/// December 31, then frozen: a past year is always re-watched from its file and in its own theme. The numbers are
/// worked out on the phone from what the sections already hold (never the Diary, Photos or Finance; the Shop's sales
/// are counted, never their money); nothing is sent anywhere.
@MainActor @Observable
final class WrappedModel {
    typealias Entry = WrappedArchiveEntry

    private(set) var entries: [Entry] = []
    /// December, and this year's Wrapped has something to show: the Today card and the Life Clock banner.
    private(set) var currentYear: Int?
    /// The year being prepared (spinner on its row).
    private(set) var preparing: Int?
    /// The Wrapped on screen (full screen cover).
    var presented: WrappedSnapshot?
    var errorMessage: String?
    /// The screens that can show the cover (the latest one that appeared does).
    private(set) var presenters: [UUID] = []
    var presenter: UUID? { presenters.last }

    let store: WrappedSnapshotStore
    @ObservationIgnored private var refreshing: Task<Void, Never>?
    @ObservationIgnored private var refreshedAt: Date?

    init(folders: LocalFolders) {
        store = WrappedSnapshotStore(directory: folders.url(.wrapped))
    }

    private func calendar(_ env: AppEnvironment) -> Calendar { env.profile.profile?.calendar ?? .autoupdatingCurrent }

    // MARK: Archive

    /// Works out the archive (saved years, past years with data, this year from December 1) off the main actor. At
    /// most once a minute unless `force`.
    func refresh(_ env: AppEnvironment, force: Bool = false) {
        if !force, let at = refreshedAt, Date().timeIntervalSince(at) < 60 { return }
        guard refreshing == nil else { return }
        refreshing = Task { [weak self] in
            await self?.rebuildArchive(env)
            self?.refreshing = nil
        }
    }

    private func rebuildArchive(_ env: AppEnvironment) async {
        let cal = calendar(env)
        let now = Date()
        let store = self.store
        // music only when the Spotifrog engine is already open (Today must not start it); its years from the play bounds
        var musicYears: [Int] = []
        if let music = env.music, let b = try? await music.library.stats.playBounds() {
            let first = cal.component(.year, from: Date(timeIntervalSince1970: Double(b.first) / 1000))
            let last = cal.component(.year, from: Date(timeIntervalSince1970: Double(b.last) / 1000))
            if first <= last { musicYears = Array(first...last) }
        }
        let sources = await Self.sources(env, music: nil, year: nil, calendar: cal)
        let playedYears = musicYears
        let thisYear = cal.component(.year, from: now)
        let built = await Task.detached(priority: .utility) { () -> (entries: [WrappedArchiveEntry], current: Int?) in
            let saved = store.savedYears()
            var withData = Set(playedYears)
            for y in WrappedBuilder.candidateYears(sources, calendar: cal) where !saved.contains(y) {
                if !WrappedPages.pages(for: WrappedBuilder.build(year: y, sources: sources, calendar: cal)).isEmpty { withData.insert(y) }
            }
            let years = WrappedAvailability.archiveYears(saved: saved, withData: Array(withData), now: now, calendar: cal)
            let entries = years.map { y -> WrappedArchiveEntry in
                let snapshot = saved.contains(y) ? (try? store.load(y)) ?? nil : nil
                let theme = snapshot.map { WrappedThemes.theme(for: $0) } ?? WrappedThemes.theme(forYear: y)
                return WrappedArchiveEntry(year: y, themeName: theme.name, cover: theme.painting(for: .opening), saved: snapshot != nil)
            }
            let out = WrappedAvailability.currentYear(now: now, calendar: cal)
            let current = out.flatMap { y in years.contains(y) && y == thisYear ? y : nil }
            return (entries, current)
        }.value
        entries = built.entries
        currentYear = built.current
        refreshedAt = Date()
    }

    // MARK: Opening

    /// Opens `year`: the saved snapshot once the year is over, else worked out now (with the Spotifrog plays) and saved.
    func open(_ year: Int, env: AppEnvironment) {
        guard preparing == nil else { return }
        preparing = year
        let cal = calendar(env)
        let store = self.store
        Task { [weak self] in
            let now = Date()
            // a frozen year needs no data at all
            let frozen = !WrappedSnapshotPolicy.isOpen(year: year, now: now, calendar: cal)
            let savedFrozen = frozen ? await Task.detached { (try? store.load(year)) ?? nil }.value : nil
            var snapshot: WrappedSnapshot?
            var failure: String?
            // the engine plays the soundtrack (and holds the year's plays)
            let music = await env.ensureMusic()
            if let savedFrozen {
                snapshot = savedFrozen
            } else {
                let sources = await Self.sources(env, music: music, year: year, calendar: cal)
                let result = await Task.detached(priority: .userInitiated) { () -> Result<WrappedSnapshot, Error> in
                    Result { try store.open(year: year, now: now, calendar: cal) { WrappedBuilder.build(year: year, sources: sources, calendar: cal) } }
                }.value
                switch result {
                case .success(let s): snapshot = s
                case .failure(let e): failure = e.localizedDescription
                }
            }
            // the page switched off later: a frozen year is shown without it too (its file is left as it is)
            if !WrappedSettings.photosPage { snapshot?.pages.removeAll { $0 == .photos } }
            // the first pages' paintings decoded before the story shows (no blank frame while they decode)
            if let snapshot, snapshot.hasStory {
                let theme = WrappedThemes.theme(for: snapshot)
                let first = WrappedStoryMotion.preload(index: 0, count: snapshot.pages.count)
                    .map { theme.painting(for: snapshot.pages[$0]).asset }
                await WrappedPaintingCache.shared.prepare(first)
            }
            guard let self else { return }
            self.preparing = nil
            if let failure { self.errorMessage = "Couldn't open \(year): \(failure)" }
            if let snapshot {
                if snapshot.hasStory {
                    // the archive is worked out again once the story closes, not under the zoom (it reads every
                    // section on the main actor and redraws the card the story is zooming out of)
                    self.presented = snapshot
                    return
                } else {
                    self.errorMessage = "Nothing to paint for \(year) yet: watch, read, listen or play a little and come back."
                }
            }
            self.refresh(env, force: true)
        }
    }

    /// The story closed: the archive (the year just saved) is worked out again once the zoom back has finished.
    func close(_ env: AppEnvironment) {
        guard presented != nil else { return }
        presented = nil
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.refresh(env, force: true)
        }
    }

    func claimPresenter(_ token: UUID) {
        presenters.removeAll { $0 == token }
        presenters.append(token)
    }

    func releasePresenter(_ token: UUID) {
        presenters.removeAll { $0 == token }
    }

    // MARK: Sources

    /// What the sections hold, read on the main actor (their models) and off it (the activity logs, the plays).
    static func sources(_ env: AppEnvironment, music: MusicService?, year: Int?, calendar: Calendar) async -> WrappedSources {
        var s = WrappedSources()
        s.tv = env.tvShows.doc
        s.books = env.books.library.books
        s.presence = env.presence.snapshots
        // "Your year in pictures": the phone's own photo index, never sent anywhere; off in the Wrapped settings
        s.photosPage = WrappedSettings.photosPage
        if s.photosPage {
            await env.photos.prepareForWrapped()
            s.photos = env.photos.photos
            s.photoLibrary = env.photos.library
            s.photoSimilar = env.photos.published?.similar ?? []
        }
        let catalog = env.movies.catalog
        let dirs = WrappedSources.activityFolders.map { env.folders.url($0) }
        let read = await Task.detached(priority: .utility) { () -> (movies: [Movie], activity: [ActivityEvent]) in
            let activity = dirs.flatMap { (try? ActivityLog(directory: $0).read().events) ?? [] }
            return (catalog.watchEvents(), activity)
        }.value
        s.movieEvents = read.movies
        s.activity = read.activity
        if let music, let year,
           let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
           let end = calendar.date(from: DateComponents(year: year + 1, month: 1, day: 1)) {
            let from = Int64(start.timeIntervalSince1970 * 1000), to = Int64(end.timeIntervalSince1970 * 1000)
            s.plays = (try? await music.library.wrappedPlays(from: from, to: to)) ?? []
        }
        return s
    }

    /// The soundtrack tracks the phone can play offline (downloaded), in order; the stories stay silent without.
    static func playable(_ soundtrack: [WrappedTrack], music: MusicService?) -> [Track] {
        guard let music else { return [] }
        return soundtrack.filter { music.tracksFolder.exists(DownloadFiles.fileName(for: $0.id)) }.map(\.track)
    }
}

/// The Wrapped's own switches (Your Wrapped › Settings).
enum WrappedSettings {
    static let photosPageKey = "wrapped.photosPage"

    /// "Your year in pictures" in the stories (on unless turned off).
    static var photosPage: Bool {
        get { UserDefaults.standard.object(forKey: photosPageKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: photosPageKey) }
    }
}

/// A year of the archive.
struct WrappedArchiveEntry: Identifiable, Equatable, Sendable {
    let year: Int
    let themeName: String
    /// The opening painting of its theme.
    let cover: WrappedPainting
    /// A snapshot exists (else it is made the first time it is opened).
    let saved: Bool
    var id: Int { year }
}

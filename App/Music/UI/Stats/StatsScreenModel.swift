import NowfrogCore
import SwiftUI

/// The app's stats page loader with its memo per period (SF `Services.statsLoader`): one for the library, kept while
/// the app runs, so reopening Stats with no new plays answers from the memo.
@MainActor
enum StatsLoaders {
    private static var cached: (library: ObjectIdentifier, loader: StatsLoader)?

    static func shared(for library: MusicLibrary) -> StatsLoader {
        let id = ObjectIdentifier(library)
        if let cached, cached.library == id { return cached.loader }
        let loader = StatsLoader(library.stats)
        cached = (id, loader)
        return loader
    }
}

/// Data of the Stats screen (SF `state/stats.ts` useStatsPage + useMilestoneBoard). The page arrives in two steps from
/// the loader with memo: first totals, bars and charts (`core`), then the costlier sections (`insights`) computed from
/// the first. Each part stays on screen until the next one arrives (changing period keeps the previous content); a
/// failed read keeps what was shown. A key already loaded is not read again (back in focus: once, only if something
/// changed).
@MainActor
@Observable
final class StatsScreenModel {
    /// First part with the instant it was asked for: the second part is asked with the same `now`.
    struct CoreResult {
        let core: StatsCore
        let now: Date
    }

    /// Second part with the key of the period it belongs to (it can still be the previous period's).
    struct InsightsResult {
        let periodKey: String
        let insights: StatsInsights
    }

    private(set) var core: CoreResult?
    /// The last read of the first part failed (shown only while there is no page).
    private(set) var coreFailed = false
    private(set) var insights: InsightsResult?
    /// Milestone board: the same medals as the Profile (whole history, not the chosen period).
    private(set) var board: [BoardMedal]?

    @ObservationIgnored private let library: MusicLibrary
    @ObservationIgnored private let loader: StatsLoader
    @ObservationIgnored private var pageKey: String?
    @ObservationIgnored private var boardKey: String?

    init(library: MusicLibrary) {
        self.library = library
        loader = StatsLoaders.shared(for: library)
    }

    /// Both parts of the page for `period`; `key` names the request (period, clock, library version, retries).
    func loadPage(_ period: StatsPeriod, key: String) async {
        guard key != pageKey else { return }
        let loader = loader
        let translator = SFText.translator
        let at = Date()
        let first: StatsCore
        do {
            first = try await loader.core(period, now: at, translator: translator)
        } catch {
            guard !Task.isCancelled else { return }
            coreFailed = true
            return
        }
        guard !Task.isCancelled else { return }
        core = CoreResult(core: first, now: at)
        coreFailed = false
        do {
            let second = try await loader.insights(first, now: at, translator: translator)
            guard !Task.isCancelled else { return }
            insights = InsightsResult(periodKey: first.period.key, insights: second)
            pageKey = key
        } catch {
            // the second part stays the previous one; it is read again at the next change
        }
    }

    /// The milestone board (SF `useMilestoneBoard`), read again with the rest of the page.
    func loadBoard(key: String) async {
        guard key != boardKey else { return }
        let queries = library.stats
        let library = library
        do {
            let medals = try await ProfileExtrasLoader.loadMilestoneBoard(queries, library: library, now: Date())
            guard !Task.isCancelled else { return }
            board = medals
            boardKey = key
        } catch {
            // the card keeps the previous board (or does not appear)
        }
    }
}

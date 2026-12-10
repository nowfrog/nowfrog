import Foundation
import NowfrogCore
import Observation
import UIKit

/// Milestone celebrations (SF `state/celebrations.ts` + the tracker wiring of `platform/services.ts`): the milestones
/// are checked when the queue starts, every time the app becomes active and when a check finds new ones (also with the
/// app open: nowfrog sends the notification too, next to the celebration). The overlay shows them one after the other (at
/// most `Celebrations.maxShown`, the others counted in «and N more» on the last). Every closed milestone (tap or 4 s)
/// moves to the seen ones; the others stay pending until their turn (closing the app halfway resumes them later).
///
/// Checks after listening: SF asks for one after every play with listened seconds and after every Favorites or
/// playlist change, at most one every `Celebrations.checkIntervalMs`. Here every library write asks (a finished play
/// saves its track first, so it is one of them); a check with nothing new costs two cheap reads.
@MainActor
@Observable
final class CelebrationQueue {
    /// Milestones of the celebration in progress, most important first; empty = no celebration.
    private(set) var shown: [Milestone] = []
    /// Milestones beyond `Celebrations.maxShown`: counted on the last («and N more») and marked seen with it.
    private(set) var rest: [Milestone] = []
    /// Milestone on screen now (index in `shown`).
    private(set) var index = 0

    @ObservationIgnored let tracker: MilestoneTracker
    @ObservationIgnored private let checks: Coalesced
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private var active: NSObjectProtocol?
    @ObservationIgnored private var stopReached: (@Sendable () -> Void)?

    /// The milestone on screen, if any.
    var current: Milestone? { index < shown.count ? shown[index] : nil }
    /// «and N more» count for the current milestone (only the last one carries it).
    var moreCount: Int { index >= shown.count - 1 ? rest.count : 0 }

    init(library: MusicLibrary) {
        let tracker = Self.makeTracker(library: library)
        self.tracker = tracker
        checks = Self.makeChecks(tracker: tracker)
        watch = Self.watchLibrary(library, checks: checks)
        active = Self.observeActive { [weak self] in
            let queue = self
            Task { await queue?.refresh() }
        }
        stopReached = tracker.subscribe(Self.reachedListener { [weak self] in
            let queue = self
            Task { await queue?.refresh() }
        })
        Task { await self.refresh() }
    }

    /// Checks the milestones and prepares a celebration with the pending ones (unless one is already running). Calls
    /// while a load is running join it.
    func refresh() async {
        if let loading {
            await loading.value
            return
        }
        // the task clears itself (SF `finally`): it runs after this assignment, both on the main actor
        let task = Task {
            await self.load()
            self.loading = nil
        }
        loading = task
        await task.value
    }

    private func load() async {
        guard shown.isEmpty else { return }
        let tracker = self.tracker
        // a failed check does not take the celebration away from the milestones already saved
        _ = try? await tracker.check()
        let pending = (try? await tracker.pending()) ?? []
        guard !pending.isEmpty, shown.isEmpty else { return }
        let plan = Celebrations.celebrationPlan(pending)
        rest = plan.rest
        index = 0
        shown = plan.shown
    }

    /// The milestone `key` was celebrated (tap or auto close): it becomes seen (the last one together with the «and N
    /// more» ones) and the celebration moves on or ends. A second call for the same milestone (tap and timer) does
    /// nothing.
    func done(_ key: String) {
        guard let current, current.key == key else { return }
        let last = index >= shown.count - 1
        let celebrated = last ? [current] + rest : [current]
        _ = tracker.celebratedTask(celebrated)
        if last {
            shown = []
            rest = []
            index = 0
        } else {
            index += 1
        }
    }

    // MARK: wiring (closures formed outside the main actor: the system and the tracker call them off it)

    nonisolated private static func makeTracker(library: MusicLibrary) -> MilestoneTracker {
        // nowfrog: also with the app open (the celebration shows too; the notification stays in Notification Center)
        let notifier = MilestoneNotifier(MilestoneLocalNotifications.notifierDeps(settings: library),
                                         translator: { SFText.translator }, presentWhileActive: true)
        let deps = MilestoneTrackerDeps(queries: library.stats, settings: library, library: library,
                                        onReached: { ms in _ = try await notifier.notify(ms) })
        return MilestoneTracker(deps)
    }

    nonisolated private static func makeChecks(tracker: MilestoneTracker) -> Coalesced {
        let delay = Int(Celebrations.checkIntervalMs)
        return Coalesced(delayMs: delay, onError: { _ in }) {
            _ = try await tracker.check()
        }
    }

    nonisolated private static func watchLibrary(_ library: MusicLibrary, checks: Coalesced) -> Task<Void, Never> {
        Task.detached {
            for await _ in await library.changes() {
                await checks.request()
            }
        }
    }

    nonisolated private static func observeActive(_ run: @escaping @MainActor @Sendable () -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil,
                                               queue: .main) { _ in
            MainActor.assumeIsolated { run() }
        }
    }

    nonisolated private static func reachedListener(_ run: @escaping @MainActor @Sendable () -> Void) -> MilestoneTracker.Listener {
        { _ in
            Task { @MainActor in run() }
        }
    }
}
